# Lacquer

A Mac app that turns a finished film master into a Blu-ray: a BDMV folder, a UDF 2.50 ISO ready for a duplicator, or a single M2TS for Toast. It burns the disc too. Drop in a ProRes, DNxHR, H.264 or HEVC file, design a menu if you want one, press Start.

Apple dropped Blu-ray output from Compressor in 2018. This fills that hole for indie filmmakers sending discs to festivals, buyers and duplicators like Kunaki.

Free and open source under GPL-3.0. Apple Silicon Macs with macOS 13 or later.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-dark.png">
  <img src="docs/screenshots/menu-light.png" alt="The Menu tab: a menu preview with Play, Scenes, Extras and subtitle buttons, six styles beside it and the pages below" width="800">
</picture>

## What it does

- **Picks the right Blu-ray format for each file.** Blu-ray has no 1080p25 or 1080p29.97, so 25p and 29.97p masters go out as 1080i carrying progressive frames, and 50p/59.94p are paired into fields. 23.976 and 24 stay 1080p. When a file's frame rate doesn't fit the format you forced, the queue says how many frames will be dropped or repeated before you encode.
- **Handles the audio layouts editors actually export.** A 5.1 stream is used as is. Six discrete mono tracks (Resolve and Premiere's usual 5.1 export) are joined into 5.1, in SMPTE order (L R C LFE Ls Rs) or film order (L C R Ls Rs LFE). Two mono tracks become stereo. A file with no audio gets a silent stereo track. Audio is AC-3: 640 kbps for 5.1, capped at 448 kbps for stereo.
- **Fits the disc.** The video bitrate is worked out from the running time and BD-25 or BD-50, capped under the Blu-ray maximum. A title that can't fit is refused before encoding starts. One that fits at a low bitrate gets a warning.
- **Converts color.** HDR (PQ or HLG) is tonemapped to SDR BT.709. SD sources are converted from BT.601. Interlaced sources are deinterlaced before scaling.
- **Selectable subtitles** from an .srt or .vtt file, converted to PGS bitmaps during the mux. Text in UTF-16 or Windows-1252 is converted to UTF-8 first.
- **Chapters** for Next and Previous on the remote, and for the menu's scene pages. Every disc can follow one setting (every 5 or 10 minutes, or times you list) or have its own list, marked while the film plays in the Chapters tab.
- **Extras.** Trailers, deleted scenes and interviews go on the same disc, each in the format that suits its own frame rate, and play from the menu.
- **Undo** for every change to a disc. The queue, with its menus and chapters, is saved and comes back after a restart.
- **Checks before it spends hours.** Free space, a writable output folder and disc fit are checked before the encode starts. Temporary streams go on the output drive, not the startup disk.
- **A queue you can stop.** Stop ends the current job and deletes its partial output. Quitting mid-encode asks first and kills ffmpeg instead of leaving it running. The Mac stays awake while the queue runs.
- **A log for every job** next to its output, with every ffmpeg and tsMuxeR command, their full output, and the encode plan.

## The window

Discs are listed on the left. The one you pick fills the rest of the window, in four tabs.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/disc-dark.png">
  <img src="docs/screenshots/disc-light.png" alt="The Disc tab: a bar showing what fills the disc, and the settings for this disc and for every disc" width="800">
</picture>

- **Disc** shows how full the disc will be and what takes the room (film, extras, menu), and holds the settings for this disc and for every disc in the list. A warning comes with a button that fixes it when there is one.
- **Chapters** plays the film. Press M to mark a chapter, type its name, drag its mark on the timeline, and choose the frame its menu picture uses. Chapters already in the file are read. Lists can be pasted or imported: plain timecodes, CSV, Resolve's Timeline Markers EDL, Premiere's marker export.
- **Menu** is the menu studio, below.
- **Extras** takes the other videos, with a name, picture and audio track for each.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/chapters-dark.png">
  <img src="docs/screenshots/chapters-light.png" alt="The Chapters tab: the film, a list of named chapters and a timeline" width="800">
</picture>

## Disc menus

Pick one of six styles, shown with your own film's picture and title, and the disc has a menu. Everything after that is optional.

- **Six styles:** Full Frame, Title Card, Typographic, Marquee, Sidebar and Poster. Change the accent and text colors, the fonts, the title size and how much the picture is darkened, or put your title art in place of the text.
- **Move things.** Drag the title or the buttons on the preview. They snap to the center and stay inside the area every TV shows.
- **Backgrounds** can be a frame of the film, a looping stretch of it, another video, or an image such as your poster. Loops dissolve from their end into their start. HDR masters are tonemapped first.
- **Music** from a file, or the sound of the looping clip.
- **Buttons:** Play, Scenes, Extras, and Subtitles On and Off, each only when the disc has something for it. Reword any of them, or switch the menu to Spanish, French, German, Italian, Portuguese or Japanese.
- **Try It** puts a remote next to the preview. The arrow keys, OK and Top Menu do what they'll do on a player.
- **Saved designs.** Keep a look under a name and use it on every disc in the queue. Each disc keeps its own title, picture and music.

The menu is real Blu-ray HDMV navigation. First Play and Top Menu open it, a scene button starts the film on that chapter's exact frame, and an extra goes back to the page it was started from. Lacquer writes the menu clips, interactive graphics and navigation files itself, then the UDF 2.50 image for ISO output; tsMuxeR still muxes the film and the extras. Without a menu, the disc plays the film as soon as it's inserted. Menus are checked with libbluray, the library VLC uses for Blu-ray menus (`Scripts/menu-check`); try a burned disc on your own player before a duplication run.

## Output modes

| Mode | Result | Use it to |
|---|---|---|
| BDMV Folder | `Film_BluRay/BDMV/…` | Burn from Lacquer or any Blu-ray burning app |
| ISO Disc Image | `Film_BluRay.iso`, UDF 2.50 | Burn from Lacquer, or upload to a duplicator |
| M2TS File Only | `Film_BluRay.m2ts` | Hand to Toast or another authoring tool (no menu, chapters or extras) |

tsMuxeR writes the ISO for a disc without a menu, and Lacquer writes it for one with a menu. An earlier version wrapped a BDMV folder with `hdiutil makehybrid`, which silently produced UDF 1.50 images that played on computers but failed on hardware players.

## Burning

**File > Burn a Disc…**, or **Burn…** on a finished disc, writes to BD-R and BD-RE. It takes any `.iso` file or a folder that holds BDMV, so discs made elsewhere burn too.

- **Copies.** Put in the next blank disc and the next copy starts.
- **Checking.** Each disc is read back and compared with the image. You can turn this off.
- **Before it writes,** Lacquer refuses an incomplete image, a disc that's too small and a BD-R that's been used. It asks before it erases a BD-RE.

Burning uses macOS's own disc recording, so it needs a burner macOS supports. The image's sectors go to the disc unchanged. Lacquer turns a BDMV folder into a temporary UDF 2.50 image first, which needs as much free space as the disc.

No one has yet tried it with a real burner. Start with a BD-RE.

## Command line

`lacquer` does what the app does without opening a window. It's inside the app; link it into a folder on your PATH:

```sh
sudo ln -s "/Applications/Lacquer.app/Contents/Resources/bin/lacquer" /usr/local/bin/lacquer
```

`~/.local/bin` works too, without `sudo`, if it's on your PATH.

```sh
lacquer plan Film.mov                       # bitrate, size and problems, without encoding
lacquer make Film.mov --mode iso --disc bd50 --output-dir ~/Discs
lacquer make Film.mov --menu poster --extra Trailer.mov=Trailer --srt Film.srt
lacquer menu preview Film.mov --menu poster --output-dir preview
lacquer check ~/Discs/Film_BluRay.iso
```

| Command | What it does |
|---|---|
| `probe` | What's in a film, and the format and audio that suit it |
| `plan`, `make` | Check or make one disc or many. `--discs` takes a JSON list where each disc has its own setup |
| `chapters`, `subtitles` | Check chapter lists and subtitle files, and convert them |
| `menu styles`, `menu fonts`, `menu designs`, `menu template`, `menu preview` | Design a menu and see it as pictures |
| `image`, `check` | Make a disc image from a BDMV folder; check that a disc is whole |
| `burners`, `eject`, `burn` | Burn a disc |
| `queue` | Read the app's list |

`lacquer COMMAND --help` has every option, with examples.

**For scripts and agents:** every command takes `--json`, which puts one JSON object on standard output and progress on standard error. `lacquer commands --json` lists every command, option and exit code.

| Exit code | Meaning |
|---|---|
| 0 | It worked, or the check passed |
| 1 | It was tried and failed |
| 2 | The command or its options are wrong; nothing was done |
| 3 | Checked, and the answer is no: a film that won't fit, a disc that isn't whole, a burn without `--yes` |
| 4 | The output is already there; add `--force` to replace it |
| 130 | Stopped with Control-C or `kill` |

`make` never replaces a disc: a name that's taken gets a number.

**Burning** needs `--burner`, even with only one connected, and `--yes`. Without `--yes` it says what it would do and stops. A rewritable disc with something on it needs `--erase` as well. No one has yet tried it with a real burner.

**Only in the app:** changing its list, its settings and its saved menu designs. The app keeps those in memory while it's open and would save over the change. The command line reads the list and the designs, and takes settings as options.

The older `Lacquer --headless` still works as it did.

## Building

Needs Xcode (or the Command Line Tools) on an Apple Silicon Mac. The name comes from disc mastering: a lacquer is the master a record or disc is pressed from.

```sh
python3 packaging/prepare_runtime.py   # pinned FFmpeg, x264, zimg, tsMuxeR; checks SHA-256
swift build
swift test                             # unit tests
Scripts/e2e_test.sh                    # real encodes of synthetic masters, checks the discs
packaging/make_dmg.sh                  # signed, notarized DMG in packaging/dist/
```

`prepare_runtime.py` builds static ffmpeg and ffprobe with only what the app uses: libx264, zimg for tonemapping, and FFmpeg's own decoders and AC-3 encoder. Nothing is downloaded at run time. `make_dmg.sh` signs with a Developer ID identity when one is in the keychain and notarizes through a notarytool keychain profile; without one it falls back to ad-hoc signing. Names, version and bundle ID live in `packaging/app.env`.

For development, `swift run Lacquer` uses Homebrew's ffmpeg and tsMuxeR if they're on the PATH, or set `DISC_TOOLS_DIR=packaging/vendor/runtime/bin`.

Intel Macs aren't supported: tsMuxeR's current releases are arm64-only for macOS, and mixing in an old x86_64 build would ship two different tsMuxeR versions.

## Why AC-3 and not Dolby Digital Plus, TrueHD or DTS

AC-3 patents expired in 2017 and FFmpeg's encoder is free to use; every Blu-ray player decodes it. E-AC-3, TrueHD, Atmos and the DTS formats are still licensed. The app says "AC-3" rather than "Dolby Digital" because the format is free and the trademark isn't.

## License

GPL-3.0, copyright MindInMotion LLC. The app bundles FFmpeg and x264 (GPL) and tsMuxeR (Apache-2.0); see `THIRD_PARTY_NOTICES.md`. Corresponding source for every release is published next to the DMG.
