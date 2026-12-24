# HDMV menu backend

How Lacquer turns a `DiscMenu` (from `Sources/Lacquer/Menus/DiscMenu.swift`) into Blu-ray menus, what has been checked, and what hasn't.

## What it produces

For BDMV folder and ISO output, when `EncodeRequest.menu` is set:

- tsMuxeR writes the film as before: `00000.m2ts/.clpi/.mpls` with chapters, AC-3 and PG subtitles.
- Each menu page gets its own clip `01000 + page`. The clip carries the page background as 1080p23.976 H.264 (a still, or moving video when `MenuPage.motion` is set), the menu's sound or silence as AC-3, and an Interactive Graphics (IG) stream holding the buttons. Lacquer writes the M2TS, CLPI and MPLS for it.
- `MovieObject.bdmv` is replaced. Object 0 is the film (title 1). Object 1 + p stores page p's default button in PSR10, then plays the page's playlist in a loop. The page's IG composition names no default button, so players take PSR10, and a loop restart keeps the viewer's selection.
- `index.bdmv` is replaced. First Play and Top Menu both open the first page.
- Everything new is also copied into `BDMV/BACKUP`.
- ISO output with a menu authors the folder in the work directory, then writes it with `UDFImageWriter`. The writer plans the whole file tree before it writes. It sizes the metadata partition from the directories, files and identifiers the tree has, never below tsMuxeR's size, so many-chapter menus fit. It lets directories span sectors, stores Latin-1 or UTF-16 names at their encoded length (254 Latin-1 or 127 other characters at most), and refuses a source without `BDMV/index.bdmv`. It writes through a temporary file that is renamed at the end, so an image written inside its own source folder is never read back into itself. `UDFImageWriter.checkLayout(menuPages:)` runs the same planning as a pre-flight check. That is a Swift port of tsMuxeR's UDF 2.50 writer. With `--constant-iso-hdr` its output is byte-identical to tsMuxeR's image of the same folder.

M2TS-only output ignores the menu, and the plan says so.

## Why not tsMuxeR for the menus

tsMuxeR 2.7.0 has no IG input. Its graphics reader (`pgsStreamReader.cpp`) passes an interactive composition segment through but labels the stream as PG (0x90). Its ISO writer only images files it muxed itself. So tsMuxeR keeps the film, and the menu clips, navigation files and image are written here.

## Navigation

| Button action | Commands |
|---|---|
| `playFilm` | GPR0 = 0, Jump Title 1 |
| `playChapter(n)` | GPR0 = n, Jump Title 1 |
| `goToPage(q)` | Jump Object 1 + q |
| `setSubtitles(on:)` | GPR2 = 1 or 0, re-select the button |

The film object turns PG stream 1 on or off from GPR2. It plays 00000.mpls from the mark in GPR0, or from the start when GPR0 is 0, and returns to the first page when the film ends. Button commands can't start playlists themselves, so they go through the film title. Chapter n is playlist mark n. tsMuxeR writes one mark per entry in `plan.chapterTimes`.

Chapters now sit on IDR frames. Chapter times snap to frame starts, the film encode forces a keyframe at each one, and the mark is rounded up to the millisecond. Before, a chapter at 20 s started at the previous GOP, 19.0 s.

### Quick or paused presses

A player runs a button's commands on its next read of the disc. A second activation before that replaces them (libbluray's `hdmv_vm_set_object`). VLC doesn't read while paused, and it handles quick key presses between reads. So in VLC 3.0.21, Subtitles Off followed by Play started the film with subtitles still on. This was reproduced with libvlc and with the VLC binary's rc interface, paused and unpaused. Every button's activated state is now a two-frame, play-once animation (objects 4i+2 and 4i+3, the same image). libbluray ignores the remote while one runs, so the second press is dropped, not the first. The lock ends when the page changes or the button is re-selected, which is after its commands ran. Re-tested in VLC: Off then quick Play, and Off then Play while paused, both play with subtitles hidden. `menu_check` covers this case with a rapid check.

## Moving backgrounds and sound

`MenuClip.swift` makes each clip's streams with ffmpeg, and `MenuMotionVideo.preview` makes the studio's half-size movie from the same filter graph.

- **Picture.** Seek to `start`, deinterlace, change rate, scale to cover `placement`, tonemap, crop, tint, place on `ground`, `overlay` on top. It's composited in RGB, as `MenuRenderer` draws, so a tinted picture matches the Typographic still. The tint is CoreGraphics' luminosity blend worked out as a grey mix and three curves.
- **Loop.** The clip opens on the frame at `start` and its last second dissolves into the second before `start`, so the last frame leads into the first. With `start` at 0 there's nothing before it, so the first frame holds under the dissolve. A source that runs out dissolves back to up to a loop's length before its end and carries on. That case renders a copy of the stretch it needs first, so a two second clip isn't decoded thirty times.
- **Rate.** 24p and 25p play at 23.976 frame for frame. Music taken from the same 25p file is slowed with it, pitch kept. Other rates drop frames. Interlaced sources go through their fields, which drops more evenly.
- **Encode.** CRF 17, peak 15 Mbit/s with a 15 Mbit buffer, closed one-second GOPs, up to three B-frames that nothing refers to, four slices, level 4.1. Noise at the peak comes to about 16 Mbit/s with the sound and transport stream.
- **Sound.** Decoded once from `start` through the pipeline's track mapping, folded to stereo, limited to -1.5 dBFS, scaled by `volume`, 0.4 s fade in, 2 s fade out before the loop point or the end of the music, whichever is first.

`Tests/LacquerTests/MenuMotionTests.swift` has a model of the player's buffers (`ClipModel`). It reads a clip's packets and fails when a frame arrives after its decode time, a buffer overflows, PCR and arrival times differ, or packets come faster than 48 Mbit/s. It runs on a synthetic minute at the peak rate and on clips authored from noisy moving video. `Scripts/menu-check/motion_check.sh LACQUER OUT_DIR` authors a whole disc with `--menu-demo --menu-motion` and checks the clip and its navigation.

## Contract notes for the designer

- `setSubtitles` buttons are rejected when the film has no subtitle track, and `playChapter(n)` when n is past the last chapter.
- Each page's button images share one palette of 255 colours plus transparent. Pages with more colours are median-cut reduced, without dithering. Flat colours and clean alpha look best.
- Every state image must match its button's `rect` size, and the rect must lie inside 1920×1080. Fractional rects are rounded.
- `loopSeconds` above 0 loops the background clip. 0 or less plays a one-second clip and holds it with an infinite still (`--menu-demo --menu-loop 0`).
- Menus are always 1080p23.976, whatever the film's format.

## Verified

`Scripts/menu-check` drives a disc through libbluray 1.5.0's HDMV navigation (the code VLC uses). Build it with `Scripts/menu-check/build.sh` (needs `brew install libbluray`).

It checks any menu, not only the demo. When the headless CLI authors a menu it writes `<name>.menu.json` next to the disc. The map lists each page's playlist and default button, and for every button its id, rect, remote neighbours, action, and a hash of each state image. Run `menu_check DISC --map <name>.menu.json`. For every page it checks:

- Entering the page draws exactly its buttons, with the default one selected.
- Every up/down/left/right edge moves the selection where the map says. A missing edge leaves it alone.
- Every button does what its action says. Play starts the film at 0 s in chapter 1. A chapter button starts its chapter at its time. A page button opens that page. Subtitles On/Off keep the menu up, and the film then plays with PG stream 1 shown or hidden.
- Top Menu from the film returns to the first page. The selection survives the menu loop restarting, or a still menu holds.

libbluray doesn't export its player registers, so PSR10 can't be read. The harness reads the selection from the overlay instead. A draw's position names the button, and the FNV-1a of its palette indices names the state. The encoder records those hashes, so the match is exact rather than a guess from brightness.

Results: the demo menu and all three designer styles (fullFrame, titleCard, typographic) pass, with 3 chapters (one scene page) and 8 chapters (two scene pages), as BDMV folders and as ISOs.

`swift test` has byte-level tests for every writer. The MPLS writer reproduces tsMuxeR's film playlist byte for byte. `Scripts/e2e_test.sh` authors a menu disc as a folder and as an ISO, mounts the ISO, checks the streams, and runs the harness when it builds.

## Not verified

No hardware player has played these discs. These choices follow the spec as libbluray and tsMuxeR read it, but only a real player can confirm them:

- IG timing. Segment decode and presentation times assume 16 Mbit/s delivery, an 8 Mpixel/s object decode rate, and a plane clear of about 130 ms. libbluray ignores IG timestamps.
- `composition_timeout_pts` and `selection_timeout_pts` are set to the clip's end, not 0. The spec text on 0 wasn't available.
- A looping menu redraws its buttons when the clip restarts (the IG epoch starts again). libbluray keeps the selection, but a player may blink the buttons.
- Large pages. A page's IG display set must fit the 1 MiB coded-data buffer. The encoder measures it and retries with 127, 63, 31 and 15 colours, then refuses the page. The 1 MiB figure is from memory of the spec, not checked against it.
- Still menu video: no B-frames, CRF 16 with a 15 Mbit/s VBV, four slices, level 4.1, one-second GOPs.
- Moving menu video at the peak rate, and how long a player pauses at the loop point.

Test plan: burn a `--menu titleCard` ISO with 8 chapters to BD-R and try it on two or three players (a PS4/PS5 or Xbox and a standalone Sony or Panasonic). Check that the menu appears, the remote moves the selection, each button works, Top Menu works during the film, and the menu loop doesn't flicker.

## Files

`Sources/Lacquer/Menus/`: `HDMVMenuAuthor` (orchestration and navigation), `MenuClip` (each clip's picture and sound), `MenuMotionVideo` (the studio's preview), `IGSEncoder` (palette, RLE, ICS/PDS/ODS/END), `M2TSMuxer`, `ClipInfoWriter`, `PlaylistWriter`, `MovieObjectWriter`, `IndexWriter`, `UDFImageWriter`, `ByteWriter`, `MenuDemo`.

CLI: `--menu-demo` adds the demo menu, and `--menu-motion SECONDS` with it plays the film behind the main page from that point. `--iso-from FOLDER --output X.iso` writes any BDMV folder as a UDF 2.50 image.
