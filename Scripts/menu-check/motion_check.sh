#!/bin/bash
# Authors a disc whose main menu moves and has sound, then checks the clip as
# a player would get it: length, decoding, the loop point, the still parts,
# the sound's level and fades, and (with menu_check built) navigation.
#
#   motion_check.sh LACQUER OUTPUT_DIR
#
# Needs DISC_TOOLS_DIR (ffmpeg, ffprobe, tsMuxeR). Leaves the disc and the
# frames it compared in OUTPUT_DIR.
set -euo pipefail
BIN="$1"; OUT="$2"
FF="$DISC_TOOLS_DIR/ffmpeg"; FP="$DISC_TOOLS_DIR/ffprobe"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"; cd "$OUT"
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1: $2"; else echo "FAIL  $1: got $2, want $3"; failures=$((failures + 1)); fi; }
within() { check "$1 ($2, limit $3..$4)" "$(awk -v v="$2" -v a="$3" -v b="$4" 'BEGIN { print (v >= a && v <= b) ? "yes" : "no" }')" yes; }

# A bar sweeps across and grain covers everything; the sound is a -9 dB tone.
[ -f film.mov ] || "$FF" -hide_banner -loglevel error -y \
    -f lavfi -i "color=c=0x24405A:s=1920x1080:r=24000/1001:d=20" -f lavfi -i "color=c=0xE0B060:s=240x700:r=24000/1001:d=20" \
    -f lavfi -i "aevalsrc=0.5*sin(2*PI*330*t):s=48000:d=20,pan=stereo|c0=c0|c1=c0" \
    -filter_complex "[0][1]overlay=x='100+t*85':y=190,noise=alls=14:allf=t,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p[v]" \
    -map "[v]" -map 2:a -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
    -c:v libx264 -preset ultrafast -crf 14 -c:a pcm_s16le film.mov
printf '1\n00:00:01,000 --> 00:00:03,000\nHello\n' > film.srt
"$BIN" --headless --one-pass --mode bdmv --input film.mov --output-dir "$OUT" --srt film.srt --chapters "0:00,0:05,0:10" \
    --menu-demo --menu-loop 8 --menu-motion 4 > run.txt
disc="$(sed -n 's/^output: //p' run.txt)"
clip="$disc/BDMV/STREAM/01000.m2ts"

check "video" "$("$FP" -v quiet -select_streams v -show_entries stream=codec_name,profile,level,width,height,r_frame_rate,color_range,color_space,color_transfer,color_primaries -of csv=p=0 "$clip" | head -1)" \
    "h264,High,1920,1080,41,tv,bt709,bt709,bt709,24000/1001"
check "frames" "$("$FP" -v quiet -count_frames -select_streams v -show_entries stream=nb_read_frames -of csv=p=0 "$clip" | head -1 | tr -d ,)" 192
# ffmpeg doesn't know the buttons' stream and takes it for MP3; the picture
# and sound are what have to decode.
check "decoding errors" "$("$FF" -v error -i "$clip" -map 0:v -map 0:a:0 -f null - 2>&1 | grep -vc mp3float || true)" 0

"$FF" -hide_banner -loglevel fatal -y -i "$clip" -map 0:v -vf "select='eq(n,0)+eq(n,1)+eq(n,96)+eq(n,190)+eq(n,191)'" -fps_mode passthrough frame%d.png
diff_of() { "$FF" -hide_banner -i "$1" -i "$2" -lavfi "[0]format=gray,${3:-null}[a];[1]format=gray,${3:-null}[b];[a][b]blend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG" -f null - 2>&1 | sed -n 's/.*YAVG=//p' | tail -1; }
# Blurred, so it's the picture that's compared and not its grain.
step="$(diff_of frame1.png frame2.png avgblur=10)"
echo "      one frame of ordinary motion differs by $step, half a loop by $(diff_of frame1.png frame3.png avgblur=10)"
within "loop point against one frame of motion" "$(diff_of frame5.png frame1.png avgblur=10)" 0 "$(awk -v s="$step" 'BEGIN { print s * 2 }')"
# Above the bar's path only the grain moves.
within "still parts stay put" "$(diff_of frame1.png frame3.png crop=1800:100:60:40,avgblur=10)" 0 1

"$FF" -hide_banner -loglevel fatal -y -i "$clip" -map 0:a:0 -f wav sound.wav
rms() { "$FF" -hide_banner -ss "$1" -t "$2" -i sound.wav -af volumedetect -f null - 2>&1 | awk '/mean_volume/ {print $5}'; }
within "sound level" "$(rms 3 1)" -11.5 -10.4   # -9 dB at 80%
within "fade in" "$(rms 0 0.1)" -60 -18
within "fade out" "$(rms 7.9 0.1)" -91 -30
if [ -x "$HERE/menu_check" ] || "$HERE/build.sh" >/dev/null 2>&1; then
    check "navigation" "$("$HERE/menu_check" "$disc" --map "$(sed -n 's/.*menu map: //p' run.txt)" | tail -1 | sed 's/: [0-9]* passed,/:/')" "ALL PASSED: 0 failed"
fi
[ "$failures" = 0 ] && echo "ALL PASSED" || { echo "$failures FAILED"; exit 1; }
