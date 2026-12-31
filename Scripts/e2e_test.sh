#!/bin/bash
# End-to-end release gate: builds synthetic masters shaped like real ones,
# runs each through the real pipeline in headless mode, and checks the
# streams and menus on the resulting discs. Run before every release:
#
#   swift build && Scripts/e2e_test.sh            every case
#   Scripts/e2e_test.sh extras moving_menu        only these
#
# Cases run side by side, E2E_JOBS at a time (4), each in its own folder.
# A case that can't be judged says SKIP and why; skips are counted at the end.
#
# Uses the tools in packaging/vendor/runtime/bin (built by
# packaging/prepare_runtime.py); override with DISC_TOOLS_DIR.
set -euo pipefail
cd "$(dirname "$0")/.."

BIN="${BIN:-.build/debug/Lacquer}"
export DISC_TOOLS_DIR="${DISC_TOOLS_DIR:-$PWD/packaging/vendor/runtime/bin}"
FF="$DISC_TOOLS_DIR/ffmpeg"
FP="$DISC_TOOLS_DIR/ffprobe"
[ -x "$BIN" ] || { echo "build first: swift build" >&2; exit 1; }
[ -x "$FF" ] || { echo "no tools in $DISC_TOOLS_DIR; run packaging/prepare_runtime.py" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/disc-e2e.XXXXXX")"
# mount_iso runs inside $(...) inside background cases, so a shell array
# wouldn't survive; keep the mount points in a file the EXIT trap can read.
MOUNTS_FILE="$WORK/mounts"
cleanup() {
    local running; running="$(jobs -p)"
    [ -z "$running" ] || kill $running 2>/dev/null || true
    if [ -f "$MOUNTS_FILE" ]; then
        # A just-mounted volume can be busy for a moment (Spotlight, a
        # reader finishing); retry, then force so no image is left mounted.
        while IFS= read -r m; do
            [ -d "$m" ] || continue
            for _ in 1 2 3 4 5; do
                hdiutil detach -quiet "$m" 2>/dev/null && break
                sleep 1
            done
            [ -d "$m" ] && hdiutil detach -quiet -force "$m" 2>/dev/null || true
        done < "$MOUNTS_FILE"
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# ---- Helpers. Inside a case, FX, OUT and RUN are its own.

q=(-hide_banner -loglevel error -y)
check() {  # check <label> <actual> <expected>
    if [ "$2" = "$3" ]; then echo "  ok   $1 = $2"; else echo "  FAIL $1 = '$2', expected '$3'"; fi
}
skip() { echo "  SKIP $1"; }
yes_if() { if "$@"; then echo yes; else echo no; fi; }
probe() {  # probe <file> <stream selector> <entry>
    "$FP" -v error -select_streams "$2" -show_entries "stream=$3" -of default=nw=1:nk=1 "$1" | head -1
}
seconds() {  # length of a clip, to the nearest second
    "$FP" -v error -show_entries format=duration -of default=nw=1:nk=1 "$1" | awk '{printf "%d", $1 + 0.5}'
}
# Each channel's zero crossings per second at 48 kHz over 2, which is its pitch.
# From 1 s to 3 s only: AC-3 pads the ends with silence that decodes to faint
# noise, full of crossings, and ffmpeg varies in how much it adds.
zero_crossings() {
    "$FF" -hide_banner -i "$1" -map 0:a -af atrim=1:3,astats=measure_overall=none:measure_perchannel=Zero_crossings_rate -f null - 2>&1 \
        | awk '/Zero crossings rate/ {printf "%d ", $NF*24000}'
}
mount_iso() {
    local m
    m="$(hdiutil attach -nobrowse -readonly "$1" | tail -1 | awk -F'\t' '{print $NF}')"
    echo "$m" >> "$MOUNTS_FILE"
    echo "$m"
}
run() {
    "$BIN" --headless --one-pass --output-dir "$OUT" "$@" > "$RUN" 2>&1 && return 0
    echo "  FAIL Lacquer stopped on: $*"; sed 's/^/       /' "$RUN"; return 1
}
output() { sed -n 's/^output: //p' "$RUN"; }
menu_map() { sed -n 's/^ *menu map: //p' "$RUN"; }
has_text() { grep -q -- "$1" "$RUN"; }
clips() { ls "$1/BDMV/STREAM" | sed 's/\.m2ts//' | tr '\n' ' ' | sed 's/ $//'; }
has_nsr03() { LC_ALL=C grep -aq NSR03 "$1"; }

# menu_check <label> <disc>: drive the disc through libbluray against the menu
# map the CLI wrote next to it.
MENU_CHECK="$PWD/Scripts/menu-check/menu_check"
menu_check() {
    [ -x "$MENU_CHECK" ] || { skip "$1 libbluray menu check: menu_check isn't built (brew install libbluray)"; return 0; }
    local log="$RUN.check"
    "$MENU_CHECK" "$2" --map "$(menu_map)" > "$log" 2>&1 || grep FAIL "$log" | sed 's/^/       /' || true
    check "$1 libbluray menu check" "$(tail -1 "$log" | sed 's/: [0-9]* passed,/:/')" "ALL PASSED: 0 failed"
}
# buttons <action>: how many buttons on the disc's menu do this.
buttons() { python3 -c 'import json, sys; print(sum(b["action"]["type"] == sys.argv[2] for p in json.load(open(sys.argv[1]))["pages"] for b in p["buttons"]))' "$(menu_map)" "$1"; }

cat > "$WORK/chapters.py" <<'PY'
"""chapters.py BDMV FFPROBE: how many chapter marks 00000.mpls has, and how
many of them lack a keyframe within the millisecond before them. A mark even
a tick before its keyframe makes players start up to a second early."""
import struct, subprocess, sys
root, ffprobe = sys.argv[1:]
d = open(root + "/PLAYLIST/00000.mpls", "rb").read()
marks = struct.unpack(">I", d[12:16])[0]
count = struct.unpack(">H", d[marks + 4:marks + 6])[0]
times = [2 * struct.unpack(">I", d[marks + 10 + 14 * i:marks + 14 + 14 * i])[0] for i in range(count)]
out = subprocess.run([ffprobe, "-v", "quiet", "-select_streams", "v", "-skip_frame", "nokey", "-show_entries",
                      "frame=pts", "-of", "csv=p=0", root + "/STREAM/00000.m2ts"], capture_output=True, text=True).stdout
keys = [int(line.strip(",")) for line in out.split()]
print(count, "marks,", sum(not any(0 <= t - k <= 95 for k in keys) for t in times), "off a keyframe")
PY
chapter_marks() { python3 "$WORK/chapters.py" "$1/BDMV" "$FP"; }

cat > "$WORK/moves.py" <<'PY'
"""moves.py A B: whether two 64x36 grey frames differ by more than compression
does. A still page scores 0.02, the test pattern's thin moving lines about 1.8."""
import sys
a, b = (open(p, "rb").read() for p in sys.argv[1:])
print("yes" if a and len(a) == len(b) and sum(abs(x - y) for x, y in zip(a, b)) / len(a) > 0.5 else "no")
PY
moves() {  # does the picture change between 1 s and 3 s?
    local t
    for t in 1 3; do
        "$FF" "${q[@]}" -i "$1" -map 0:v -ss "$t" -frames:v 1 -vf scale=64:36,format=gray -f rawvideo "$OUT/frame$t.gray" 2>/dev/null
    done
    python3 "$WORK/moves.py" "$OUT/frame1.gray" "$OUT/frame3.gray"
}

# film <file> <seconds> [size] [rate] [pitch]
film() {
    "$FF" "${q[@]}" -f lavfi -i "testsrc2=s=${3:-1280x720}:r=${4:-24000/1001}:d=$2" -f lavfi -i "sine=f=${5:-440}:d=$2" \
        -ac 2 -c:v libx264 -preset ultrafast -c:a aac "$1"
}
subtitles() { printf '1\n00:00:01,000 --> 00:00:03,000\nHello\n' > "$1"; }

# ---- Cases

mono_iso() {
    echo "== discrete mono → 5.1 ISO"
    # Resolve-style 5.1 master: six discrete mono tracks, L R C LFE Ls Rs.
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=1920x1080:r=24000/1001:d=5 \
        $(for f in 220 330 440 60 550 880; do printf -- "-f lavfi -i sine=f=$f:d=5:r=48000 "; done) \
        -map 0:v $(for i in 1 2 3 4 5 6; do printf -- "-map $i:a "; done) \
        -c:v prores_ks -profile:v 1 -c:a pcm_s24le "$FX/mono6.mov"
    run --mode iso --input "$FX/mono6.mov" || return 0
    local iso m s pitches fl fr fc lfe sl sr
    iso="$OUT/mono6_BluRay.iso"
    check "UDF 2.50 anchor" "$(yes_if has_nsr03 "$iso")" "yes"
    m="$(mount_iso "$iso")"
    s="$m/BDMV/STREAM/00000.m2ts"
    check "volume label" "$(diskutil info "$m" | awk -F': *' '/Volume Name/ {print $2}')" "MONO6"
    check "audio channels" "$(probe "$s" a:0 channels)" "6"
    check "video rate" "$(probe "$s" v:0 r_frame_rate)" "24000/1001"
    pitches="$(zero_crossings "$s")"
    read -r fl fr fc lfe sl sr <<< "$pitches"
    check "C channel is the 440 Hz track" "$([ "$fc" -gt 400 ] && [ "$fc" -lt 480 ] && echo yes || echo "no ($pitches)")" "yes"
    check "LFE channel is the 60 Hz track" "$([ "$lfe" -gt 40 ] && [ "$lfe" -lt 90 ] && echo yes || echo "no ($pitches)")" "yes"
    check "chapters in playlist" "$(yes_if [ -s "$m/BDMV/PLAYLIST/00000.mpls" ])" "yes"
}

interlaced_folder() {
    echo "== 29.97p → 1080i29.97 BDMV, chapters at odd times"
    film "$FX/phone.mp4" 6 1920x1080 30000/1001
    # 1.001 s is frame 30 exactly, where rounding a tick down shows.
    run --mode bdmv --input "$FX/phone.mp4" --chapters "0:01.001,0:02.217,0:04.4" || return 0
    local s="$OUT/phone_BluRay/BDMV/STREAM/00000.m2ts"
    check "field order" "$(probe "$s" v:0 field_order)" "tt"
    check "video rate" "$(probe "$s" v:0 r_frame_rate)" "30000/1001"
    check "audio channels" "$(probe "$s" a:0 channels)" "2"
    check "audio bitrate capped" "$(probe "$s" a:0 bit_rate)" "448000"
    check "chapters on keyframes" "$(chapter_marks "$OUT/phone_BluRay")" "4 marks, 0 off a keyframe"
}

hdr_m2ts() {
    echo "== HLG → tonemapped 1080i25 M2TS"
    # HLG HDR, 25p, no audio. x265 isn't in the minimal build, so tag 10-bit ProRes as HLG.
    # prores_ks only writes color tags that arrive on the frames, hence setparams.
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=1920x1080:r=25:d=4 \
        -vf "format=yuv422p10le,setparams=color_trc=arib-std-b67:color_primaries=bt2020:colorspace=bt2020nc" \
        -c:v prores_ks -profile:v 2 "$FX/hlg.mov"
    run --mode m2ts --input "$FX/hlg.mov" || return 0
    local s="$OUT/hlg_BluRay.m2ts"
    check "tonemap noted" "$(yes_if has_text 'Lacquer converts it to SDR')" "yes"
    check "transfer" "$(probe "$s" v:0 color_transfer)" "bt709"
    check "silent audio track" "$(probe "$s" a:0 codec_name)" "ac3"
}

quoted_name_iso() {
    echo "== quote in file name, no audio → ISO"
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=1280x720:r=24:d=4 -c:v libx264 -preset ultrafast "$FX/quote \"name\".mov"
    run --mode iso --input "$FX/quote \"name\".mov" || return 0
    local iso m
    iso="$OUT/quote 'name'_BluRay.iso"
    check "output renamed" "$(yes_if [ -f "$iso" ])" "yes"
    m="$(mount_iso "$iso")"
    check "upscaled to 1080" "$(probe "$m/BDMV/STREAM/00000.m2ts" v:0 height)" "1080"
    check "audio channels" "$(probe "$m/BDMV/STREAM/00000.m2ts" a:0 channels)" "2"
}

odd_sources() {
    echo "== anamorphic, cover art, short clip"
    # Anamorphic NTSC widescreen: a 120×120 stored square must come out 32:27 wide.
    local ff_box="drawbox=x=300:y=180:w=120:h=120:c=white:t=fill" mode
    "$FF" "${q[@]}" -f lavfi -i "color=c=black:s=720x480:r=24000/1001:d=3,$ff_box" -vf setsar=32/27 -c:v libx264 -preset ultrafast "$FX/anamorphic.mov"
    # Cover art stored before the film's video stream.
    "$FF" "${q[@]}" -f lavfi -i color=c=blue:s=64x64 -frames:v 1 "$FX/cover.png"
    "$FF" "${q[@]}" -f lavfi -i "testsrc2=s=1920x1080:r=24:d=3" -i "$FX/cover.png" -map 1:v -map 0:v -c:v:0 png -c:v:1 libx264 -preset ultrafast -disposition:v:0 attached_pic "$FX/covered.mp4"
    # Three seconds of flat grey: tiny output that must still pass the size check.
    "$FF" "${q[@]}" -f lavfi -i "color=c=gray:s=320x240:r=24:d=3" -c:v libx264 "$FX/short.mov"
    if run --mode m2ts --standard 1080p23.976 --input "$FX/anamorphic.mov"; then
        "$FF" "${q[@]}" -ss 1 -i "$OUT/anamorphic_BluRay.m2ts" -frames:v 1 -vf "crop=1920:1080,format=gray" -f rawvideo "$OUT/frame.gray"
        check "anamorphic square shape (32:27 ≈ 1.18)" "$(python3 -c "
import sys
w, h, d = 1920, 1080, open(sys.argv[1], 'rb').read()
xs = [i % w for i, b in enumerate(d) if b > 128]; ys = [i // w for i, b in enumerate(d) if b > 128]
print('%.2f' % ((max(xs) - min(xs) + 1) / (max(ys) - min(ys) + 1)))" "$OUT/frame.gray")" "1.18"
    fi
    if run --mode m2ts --input "$FX/covered.mp4"; then
        check "film used, not cover art" "$(probe "$OUT/covered_BluRay.m2ts" v:0 width)" "1920"
    fi
    for mode in m2ts bdmv iso; do run --mode "$mode" --input "$FX/short.mov" && check "3 s clip as $mode" ok ok; done
}

sync() {
    echo "== picture and sound that don't start together"
    # A flash and a beep at the same moment, 2 s into the file. The sound
    # starts 0.5 s after the picture in one file and leads in the others, the
    # last of which opens on a track the disc doesn't use.
    local name v a spare flash beep
    for name in "late 0 0.5" "early 0.5 0" "spare 1 0.5 -map 2"; do
        read -r name v a spare <<< "$name"
        "$FF" "${q[@]}" -f lavfi -i "color=black:s=640x360:r=24:d=4,drawbox=c=white:t=fill:enable='between(t,2-$v,2.2-$v)'" \
            -bf 0 -c:v libx264 -preset ultrafast "$FX/v.mkv"
        "$FF" "${q[@]}" -f lavfi -i "sine=f=1000:d=4:r=48000,volume='between(t,2-$a,2.2-$a)':eval=frame" -c:a pcm_s16le "$FX/a.mkv"
        "$FF" "${q[@]}" -itsoffset "$v" -i "$FX/v.mkv" -itsoffset "$a" -i "$FX/a.mkv" \
            -f lavfi -i "sine=f=300:d=4:r=48000" -map 0 -map 1 $spare -c copy "$FX/$name.mkv"
        run --mode m2ts --audio 1 --input "$FX/$name.mkv" || continue
        flash="$("$FF" -hide_banner -i "$OUT/${name}_BluRay.m2ts" -map 0:v -vf blackdetect=d=0.5:pix_th=0.3 -f null - 2>&1 | sed -n 's/.*black_end:\([0-9.]*\).*/\1/p' | head -1)"
        beep="$("$FF" -hide_banner -i "$OUT/${name}_BluRay.m2ts" -map 0:a -af silencedetect=n=-40dB:d=0.5 -f null - 2>&1 | sed -n 's/.*silence_end: \([0-9.]*\).*/\1/p' | head -1)"
        check "$name sound stays with the picture" "$(awk -v f="$flash" -v b="$beep" 'BEGIN { d = b - f; print (f > 0 && d > -0.05 && d < 0.05) ? "yes" : "no (flash " f ", beep " b ")" }')" "yes"
    done
}

demo_menu() {
    echo "== menus: demo menu on a BDMV folder and a UDF 2.50 ISO"
    film "$FX/menufilm.mp4" 6
    subtitles "$FX/menufilm.srt"
    local mode disc d
    for mode in bdmv iso; do
        run --mode "$mode" --input "$FX/menufilm.mp4" --chapters "0:00,0:03.217" --srt "$FX/menufilm.srt" --menu-demo --menu-loop 5 || continue
        disc="$(output)"; d="$disc"
        if [ "$mode" = iso ]; then
            check "menu ISO UDF 2.50 anchor" "$(yes_if has_nsr03 "$disc")" "yes"
            d="$(mount_iso "$disc")"
        fi
        check "$mode menu clips" "$(clips "$d")" "00000 01000 01001"
        check "$mode menu stream" "$(probe "$d/BDMV/STREAM/01000.m2ts" v:0 r_frame_rate)" "24000/1001"
        check "$mode film keeps subtitles" "$(probe "$d/BDMV/STREAM/00000.m2ts" s:0 codec_name)" "hdmv_pgs_subtitle"
        check "$mode backup copies" "$(yes_if cmp -s "$d/BDMV/index.bdmv" "$d/BDMV/BACKUP/index.bdmv")" "yes"
        menu_check "$mode demo" "$disc"
    done
}

styled_menus() {  # styled_menus <style>
    echo "== menus: $1, scene paging, folder and ISO"
    film "$FX/styled.mp4" 9
    subtitles "$FX/styled.srt"
    local variant mode chapters
    # Eight chapters page the 3×2 scene grid; three fit on one page.
    for variant in "bdmv 0:00,0:01,0:02,0:03,0:04,0:05,0:06,0:07" "iso 0:00,0:03,0:06"; do
        read -r mode chapters <<< "$variant"
        run --mode "$mode" --input "$FX/styled.mp4" --chapters "$chapters" --srt "$FX/styled.srt" \
            --menu "$1" --menu-title "The Long Goodbye" || continue
        menu_check "$1 $mode $(tr -cd , <<< "$chapters" | wc -c | awk '{print $1 + 1}')ch" "$(output)"
    done
}
style_fullFrame() { styled_menus fullFrame; }
style_titleCard() { styled_menus titleCard; }
style_typographic() { styled_menus typographic; }

many_chapters() {
    echo "== menus: 100 chapters (14 menu pages) as a UDF 2.50 ISO"
    # More files and folders than tsMuxeR's fixed metadata reservation holds.
    # Half a second apart, the closest chapters can be.
    film "$FX/many.mp4" 51 640x360
    local many d
    many="$(awk 'BEGIN { for (i = 0; i < 100; i++) printf "%s%d.%d", (i ? "," : ""), i / 2, i % 2 * 5 }')"
    run --mode iso --input "$FX/many.mp4" --chapters "$many" --menu-demo --menu-loop 2 || return 0
    d="$(mount_iso "$(output)")"
    check "100-chapter menu clips" "$(clips "$d" | wc -w | tr -d ' ')" "15"
    menu_check "100-chapter iso" "$(output)"
}

extras_sources() {
    film "$FX/feature.mp4" 6
    subtitles "$FX/feature.srt"
    film "$FX/trailer.mp4" 4 640x360 25 700
    # 59.94p with no sound, and an "=" in the name.
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=640x360:r=60000/1001:d=3 -c:v libx264 -preset ultrafast "$FX/making=of.mp4"
    echo '[{"time":0,"name":"Arrival"},{"time":1.001},{"time":3.217,"name":"Crossing","frame":4}]' > "$FX/chapters.json"
}
extras_args() {
    args=(--input "$FX/feature.mp4" --srt "$FX/feature.srt" --chapters-file "$FX/chapters.json"
          --extra "$FX/trailer.mp4=The Trailer" --extra "$FX/making=of.mp4")
}
extras_disc() {  # extras_disc <mode>
    echo "== extras: film, chapters, subtitles, a 25p and a 59.94p extra, as $1"
    extras_sources
    local args disc d s n
    extras_args
    run --mode "$1" "${args[@]}" --menu-demo --menu-loop 5 || return 0
    check "stage names the extra" "$(yes_if has_text 'Encoding extra 2 of 2')" "yes"
    disc="$(output)"; d="$disc"
    [ "$1" = bdmv ] || d="$(mount_iso "$disc")"
    s="$d/BDMV/STREAM"
    check "clips" "$(clips "$d")" "00000 00001 00002 01000 01001 01002"
    for n in "00000 24000/1001 2 6" "00001 25/1 2 4" "00002 30000/1001 2 3"; do
        read -r n rate channels length <<< "$n"
        check "$n" "$(probe "$s/$n.m2ts" v:0 width)×$(probe "$s/$n.m2ts" v:0 height) $(probe "$s/$n.m2ts" v:0 r_frame_rate), $(probe "$s/$n.m2ts" a:0 channels) channels, $(seconds "$s/$n.m2ts") s" \
            "1920×1080 $rate, $channels channels, $length s"
        check "$n backups" "$(yes_if cmp -s "$d/BDMV/PLAYLIST/$n.mpls" "$d/BDMV/BACKUP/PLAYLIST/$n.mpls") $(yes_if cmp -s "$d/BDMV/CLIPINF/$n.clpi" "$d/BDMV/BACKUP/CLIPINF/$n.clpi")" "yes yes"
    done
    check "00001 is the trailer (700 Hz)" "$(zero_crossings "$s/00001.m2ts" | awk '{print ($1 > 650 && $1 < 750) ? "yes" : "no (" $1 ")"}')" "yes"
    check "chapters on keyframes" "$(chapter_marks "$d")" "3 marks, 0 off a keyframe"
    check "buttons that play an extra" "$(buttons playExtra)" "3"
    menu_check "extras $1" "$disc"
}
extras_folder() { extras_disc bdmv; }
extras_iso() { extras_disc iso; }

extras_designed() {
    echo "== extras on the designer's menu"
    extras_sources
    local args
    extras_args
    run --mode bdmv "${args[@]}" --menu titleCard || return 0
    check "buttons that play an extra" "$(buttons playExtra)" "2"
    menu_check "extras titleCard" "$(output)"
}

extras_hdr_surround() {
    echo "== extras: an HLG one without sound and a 5.1 one"
    film "$FX/feature.mp4" 6
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=1920x1080:r=25:d=3 \
        -vf "format=yuv422p10le,setparams=color_trc=arib-std-b67:color_primaries=bt2020:colorspace=bt2020nc" \
        -c:v prores_ks -profile:v 2 "$FX/hlg.mov"
    # A different pitch in each channel, so a swapped or lost one shows.
    "$FF" "${q[@]}" -f lavfi -i testsrc2=s=1280x720:r=24000/1001:d=4 \
        -f lavfi -i "aevalsrc=0.2*sin(2*PI*300*t)|0.2*sin(2*PI*500*t)|0.2*sin(2*PI*700*t)|0.2*sin(2*PI*60*t)|0.2*sin(2*PI*900*t)|0.2*sin(2*PI*1100*t):c=5.1:s=48000:d=4" \
        -c:v libx264 -preset ultrafast -c:a pcm_s16le "$FX/surround.mov"
    run --mode bdmv --menu fullFrame --input "$FX/feature.mp4" --extra "$FX/hlg.mov=HDR" --extra "$FX/surround.mov=Surround" || return 0
    local s; s="$(output)/BDMV/STREAM"
    check "the film" "$(probe "$s/00000.m2ts" v:0 color_transfer), $(probe "$s/00000.m2ts" a:0 channels) channels" "bt709, 2 channels"
    check "the HLG extra" "$(probe "$s/00001.m2ts" v:0 color_transfer) $(probe "$s/00001.m2ts" v:0 pix_fmt) $(probe "$s/00001.m2ts" v:0 r_frame_rate), $(probe "$s/00001.m2ts" a:0 channels) channels" "bt709 yuv420p 25/1, 2 channels"
    check "the 5.1 extra" "$(probe "$s/00002.m2ts" v:0 r_frame_rate), $(probe "$s/00002.m2ts" a:0 codec_name) $(probe "$s/00002.m2ts" a:0 channel_layout)" "24000/1001, ac3 5.1(side)"
    check "its channels in order" "$(zero_crossings "$s/00002.m2ts" | awk '{print ($1>270 && $1<330 && $2>470 && $2<530 && $3>670 && $3<730 && $4>50 && $4<70 && $5>870 && $5<930 && $6>1070 && $6<1130) ? "yes" : "no (" $0 ")"}')" "yes"
    menu_check "HDR and 5.1 extras" "$(output)"
}

moving_menu() {
    echo "== menus: moving background with music, through --menu-template"
    film "$FX/feature.mp4" 9
    "$FF" "${q[@]}" -f lavfi -i sine=f=1000:d=8:r=44100 -ac 2 -c:a pcm_s16le "$FX/music.wav"
    cat > "$FX/template.json" <<JSON
{"style": "fullFrame", "title": "Moving", "background": {"filmClip": {"start": 1}}, "loopSeconds": 5,
 "music": {"file": {"path": "$FX/music.wav", "start": 0}}, "musicVolume": 0.8}
JSON
    run --mode bdmv --input "$FX/feature.mp4" --chapters "0:00,0:02,0:04" --menu-template "$FX/template.json" || return 0
    local s; s="$(output)/BDMV/STREAM"
    check "main page moves" "$(moves "$s/01000.m2ts")" "yes"
    check "scenes page is a still" "$(moves "$s/01001.m2ts")" "no"
    check "main page clip" "$(probe "$s/01000.m2ts" v:0 r_frame_rate), $(seconds "$s/01000.m2ts") s" "24000/1001, 5 s"
    local n
    for n in 01000 01001; do
        check "$n plays the music (1000 Hz)" "$(zero_crossings "$s/$n.m2ts" | awk '{print ($1 > 950 && $1 < 1050) ? "yes" : "no (" $1 ")"}')" "yes"
    done
    menu_check "moving" "$(output)"
}

refusals() {
    echo "== what can't work is refused before encoding"
    # 60 hours at 1 fps: past what BD-25 holds even at the 1 Mbps floor.
    "$FF" "${q[@]}" -f lavfi -i color=c=black:s=64x64:r=1:d=216000 -c:v libx264 -preset ultrafast "$FX/marathon.mkv"
    film "$FX/short.mp4" 2 320x180
    status() { local code=0; "$BIN" --headless --output-dir "$OUT/none" "$@" > "$RUN" 2>&1 || code=$?; echo "$code"; }
    check "too long for BD-25" "$(status --plan-only --input "$FX/marathon.mkv")" "1"
    check "too long is fine as M2TS" "$(status --plan-only --mode m2ts --input "$FX/marathon.mkv")" "0"
    check "an extra too long for BD-25" "$(status --plan-only --menu-demo --input "$FX/short.mp4" --extra "$FX/marathon.mkv")" "1"
    check "a missing extra" "$(status --menu-demo --input "$FX/short.mp4" --extra "$FX/gone.mov=Trailer")" "1"
    check "missing menu music" "$(echo '{"music":{"file":{"path":"/nowhere/song.wav","start":0}}}' > "$FX/t.json"; status --input "$FX/short.mp4" --menu-template "$FX/t.json")" "1"
    check "menu music with no sound in it" "$(echo "{\"music\":{\"file\":{\"path\":\"$FX/marathon.mkv\",\"start\":0}}}" > "$FX/t.json"; status --input "$FX/short.mp4" --menu-template "$FX/t.json")" "1"
    check "nothing written" "$(yes_if [ ! -e "$OUT/none" ])" "yes"
    status --plan-only --mode m2ts --menu-demo --input "$FX/short.mp4" --extra "$FX/short.mp4" > /dev/null
    check "extras left out of an M2TS, and said so" "$(yes_if has_text 'the extras are left off')" "yes"
}

command_line() {
    echo "== the command line: make, check, image"
    film "$FX/feature.mp4" 4
    film "$FX/trailer.mp4" 2 640x360 25 700
    subtitles "$FX/feature.srt"
    cli() { local code=0; "$BIN" --cli "$@" > "$RUN" 2> "$RUN.err" || code=$?; echo "$code"; }
    json() { python3 -c 'import json, sys; print(eval("d" + sys.argv[2], {"d": json.load(open(sys.argv[1]))}))' "$RUN" "$1"; }
    local iso folder clip
    cat > "$FX/discs.json" <<JSON
[{"input": "$FX/feature.mp4", "mode": "iso", "menu": "poster", "srt": "$FX/feature.srt", "chapters": "0:01,0:02",
  "extra": ["$FX/trailer.mp4=The Trailer"]}, {"input": "$FX/trailer.mp4"}]
JSON
    check "make, a disc of each kind" "$(cli make --discs "$FX/discs.json" --one-pass --output-dir "$OUT" --json)" "0"
    iso="$(json '["discs"][0]["output"]')"; folder="$(json '["discs"][1]["output"]')"
    check "the image" "$(clips "$(mount_iso "$iso")")" "00000 00001 01000 01001"
    check "the folder" "$(clips "$folder")" "00000"
    check "check passes the image" "$(cli check "$iso" --json) $(json '["whole"]')" "0 True"
    check "check passes the folder" "$(cli check "$folder")" "0"
    check "image from the folder" "$(cli image "$folder" --output "$OUT/again.iso")" "0"
    check "image won't replace it" "$(cli image "$folder" --output "$OUT/again.iso")" "4"
    check "image replaces it with --force" "$(cli image "$folder" --output "$OUT/again.iso" --force) $(cli check "$OUT/again.iso")" "0 0"
    check "check passes a folder with a menu and an extra" "$(cli check "$(mount_iso "$iso")")" "0"
    mv "$folder/BDMV/PLAYLIST/00000.mpls" "$FX/"
    check "check finds the playlist gone" "$(cli check "$folder")" "3"
    mv "$FX/00000.mpls" "$folder/BDMV/PLAYLIST/"
    clip="$folder/BDMV/STREAM/00000.m2ts"
    python3 -c 'import os, sys; os.truncate(sys.argv[1], os.path.getsize(sys.argv[1]) - 6144)' "$clip"
    check "check finds a clip cut short" "$(cli check "$folder" --json) $(json '["whole"]')" "3 False"
    check "menu preview" "$(cli menu preview "$FX/feature.mp4" --menu marquee --output-dir "$OUT/menu" --json) $(json '["pages"][0]["buttons"][0]["does"]')" "0 play"
    check "no menu picture replaced" "$(cli menu preview "$FX/feature.mp4" --output-dir "$OUT/menu")" "4"
}

# ---- Run them side by side, longest first, and print each in one piece.

ALL="style_fullFrame style_titleCard style_typographic many_chapters extras_iso extras_folder extras_designed extras_hdr_surround
     demo_menu moving_menu odd_sources mono_iso interlaced_folder sync quoted_name_iso hdr_m2ts command_line refusals"
CASES="${*:-$ALL}"
# Rebuild when missing or older than its source, so a stale binary can't test old logic.
[ -x "$MENU_CHECK" ] && [ "$MENU_CHECK" -nt Scripts/menu-check/menu_check.c ] || Scripts/menu-check/build.sh >/dev/null 2>&1 || true
for name in $CASES; do
    declare -F "$name" > /dev/null || { echo "no case called $name; there are: "$ALL >&2; exit 2; }
done
for name in $CASES; do
    while [ "$(jobs -rp | wc -l)" -ge "${E2E_JOBS:-4}" ]; do sleep 0.3; done
    (
        FX="$WORK/$name/fx"; OUT="$WORK/$name/out"; RUN="$WORK/$name/run.txt"
        mkdir -p "$FX" "$OUT"
        "$name" > "$WORK/$name.txt" 2>&1
        touch "$WORK/$name.finished"
        rm -rf "$FX"
    ) &
done
wait
for name in $CASES; do
    cat "$WORK/$name.txt"
    # A case that broke off part way would otherwise pass on what it got to.
    [ -f "$WORK/$name.finished" ] || echo "  FAIL $name stopped before its end" | tee -a "$WORK/$name.txt"
done
count() { local n=0 name; for name in $CASES; do n=$((n + $(grep -c "^  $1 " "$WORK/$name.txt" || true))); done; echo "$n"; }
failures="$(count FAIL)"; skipped="$(count SKIP)"

echo
[ "$skipped" -eq 0 ] || echo "$skipped skipped (see SKIP above)"
if [ "$failures" -eq 0 ]; then echo "PASS"; else echo "FAILED: $failures check(s)"; exit 1; fi
