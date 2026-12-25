# HDMV menu backend

How Lacquer turns a `DiscMenu` (from `Sources/Lacquer/Menus/DiscMenu.swift`) into Blu-ray menus, what has been checked, and what hasn't.

## What it produces

For BDMV folder and ISO output, when `EncodeRequest.menu` is set:

- tsMuxeR writes the film as before: `00000.m2ts/.clpi/.mpls` with chapters, AC-3 and PG subtitles.
- Each menu page gets its own clip `01000 + page`. The clip carries the page background as 1080p23.976 H.264 (a still, or moving video when `MenuPage.motion` is set), the menu's sound or silence as AC-3, and an Interactive Graphics (IG) stream holding the buttons. Lacquer writes the M2TS, CLPI and MPLS for it.
- Each extra (`EncodeRequest.extras`) is a title of its own: clip and playlist `00001 + n`, in the format that suits its own frame rate. See "Extras" below.
- `MovieObject.bdmv` is replaced. Object 0 is the film (title 1). Object 1 + p stores page p's default button in PSR10, then plays the page's playlist in a loop. The page's IG composition names no default button, so players take PSR10, and a loop restart keeps the viewer's selection. Object 1 + pages + n is extra n (title 2 + n).
- `index.bdmv` is replaced. First Play and Top Menu both open the first page. The titles are the film, then the extras in order.
- Everything new is also copied into `BDMV/BACKUP`.
- ISO output with a menu authors the folder in the work directory, then writes it with `UDFImageWriter`. The writer plans the whole file tree before it writes. It sizes the metadata partition from the directories, files and identifiers the tree has, never below tsMuxeR's size, so many-chapter menus fit. It lets directories span sectors, stores Latin-1 or UTF-16 names at their encoded length (254 Latin-1 or 127 other characters at most), and refuses a source without `BDMV/index.bdmv`. It writes through a temporary file that is renamed at the end, so an image written inside its own source folder is never read back into itself. `UDFImageWriter.checkLayout(menuPages:extras:)` runs the same planning as a pre-flight check. That is a Swift port of tsMuxeR's UDF 2.50 writer. With `--constant-iso-hdr` its output is byte-identical to tsMuxeR's image of the same folder.

M2TS-only output ignores the menu and the extras, and the plan says so. Extras without a menu are left off too, since nothing could reach them.

## Extras

The pipeline works in this order: check every input, render the menu, encode and mux each extra, encode the film, author the disc.

- **Checks first.** The film, every extra, the subtitles and the menu's own files have to be there. The film and extras are probed again and compared with what they were when added (`EncodePipeline.encodesTheSame`). Once the menu is drawn, `HDMVMenuAuthor.check` rehearses writing it: navigation, every page's graphics, and a second each of the moving background and the sound. So whatever the writer would refuse, such as a button off the frame or graphics too big for a player, stops the disc before the encode and not after it.
- **Extras before the film.** They're short, so whatever is wrong with one shows up before the hours the film takes. Failures and log sections name the extra.
- **Muxing.** tsMuxeR writes one title per run, so each extra is muxed into a folder of its own with `--mplsOffset` and `--m2tsOffset` set to its number. `BDMVAuthor.moveTitle` then moves its clip, clip info and playlist, and their `BACKUP` copies, into the film's folder. tsMuxeR's index and movie objects for it are dropped.
- **Numbers.** 00000 is the film, 00001 to 00998 the extras, 01000 up the menu pages. The film and 998 extras are 999 titles, the most a disc can have.
- **Size.** One video bitrate covers the film and extras. Sound is counted per title, because a 5.1 extra takes more than a stereo film. The free-space check and the progress bar go by the total. A disc that still comes out over capacity gets a warning in the log.

## Why not tsMuxeR for the menus

tsMuxeR 2.7.0 has no IG input. Its graphics reader (`pgsStreamReader.cpp`) passes an interactive composition segment through but labels the stream as PG (0x90). Its ISO writer only images files it muxed itself. So tsMuxeR keeps the film, and the menu clips, navigation files and image are written here.

## Navigation

| Button action | Commands |
|---|---|
| `playFilm` | GPR0 = 0, Jump Title 1 |
| `playChapter(n)` | GPR0 = n, Jump Title 1 |
| `goToPage(q)` | Jump Object 1 + q |
| `setSubtitles(on:)` | GPR2 = 1 or 0, re-select the button |
| `playExtra(n)` | GPR3 = which of extra n's buttons this is, Jump Title 2 + n |

The film object turns PG stream 1 on or off from GPR2. It moves GPR0 to GPR1 and clears GPR0, plays 00000.mpls from the mark in GPR1, or from the start when that's 0, and returns to the first page when the film ends. Button commands can't start playlists themselves, so they go through the film title. Chapter n is playlist mark n. tsMuxeR writes one mark per entry in `plan.chapterTimes`.

An extra's object moves GPR3 to GPR1 and clears GPR3, plays its playlist, then looks at GPR1. Each button that can start the extra has a number, counted from 1 through the pages in order. The object has a loop of its own for each one, which shows that button's page with that button selected. So the viewer lands on the page they left, on the extra they just watched. GPR1 is 0 when the title was opened from the player's own title search, and then the disc goes to the first page. The object only uses commands the film and page objects already use (Move, compare, GoTo, SetButtonPage, PlayPL, Jump Object).

A title search starts a title's object without a button, and registers keep their values until the disc comes out. That's why both kinds of title take their register and clear it. Without that, a search for title 1 after a scene had been picked started the film at that scene again, and an extra found by search ended on the button that last started it. The register is cleared before the playlist starts, because nothing after PlayPL runs when the viewer leaves with Top Menu. GPR2 is kept on purpose: subtitles stay the way they were set.

Chapters sit on IDR frames. `EncodePlan.chapters` is the one list the encoder, the playlist and the menu use: chapter times snap to frame starts, the film encode forces a keyframe at each one, and the mark is rounded up to the millisecond. A chapter in the last half second is left out. tsMuxeR converts a mark to 45 kHz ticks and rounds down, which put about one time in twelve a tick before its keyframe, and players then started up to a second early. The meta file now gives ten microseconds more than the time, which is always enough and never a whole tick. `e2e_test.sh` reads the marks and keyframes back from finished discs and compares them.

### Quick or paused presses

A player runs a button's commands on its next read of the disc. A second activation before that replaces them (libbluray's `hdmv_vm_set_object`). VLC doesn't read while paused, and it handles quick key presses between reads. So in VLC 3.0.21, Subtitles Off followed by Play started the film with subtitles still on. This was reproduced with libvlc and with the VLC binary's rc interface, paused and unpaused. Every button's activated state is now a two-frame, play-once animation (objects 4i+2 and 4i+3, the same image). libbluray ignores the remote while one runs, so the second press is dropped, not the first. The lock ends when the page changes or the button is re-selected, which is after its commands ran. Re-tested in VLC: Off then quick Play, and Off then Play while paused, both play with subtitles hidden. `menu_check` covers this case with a rapid check.

## Moving backgrounds and sound

`MenuClip.swift` makes each clip's streams with ffmpeg, and `MenuMotionVideo.preview` makes the studio's half-size movie from the same filter graph.

- **Picture.** Seek to `start`, deinterlace, change rate, scale to cover `placement`, tonemap, crop, tint, place on `ground`, `overlay` on top. It's composited in RGB, as `MenuRenderer` draws, so a tinted picture matches the Typographic still. The tint is CoreGraphics' luminosity blend worked out as a grey mix and three curves.
- **Loop.** The clip opens on the frame at `start` and its last second dissolves into the second before `start`, so the last frame leads into the first. With `start` at 0 there's nothing before it, so the first frame holds under the dissolve. A source that runs out dissolves back to up to a loop's length before its end and carries on. That case renders a copy of the stretch it needs first, so a two second clip isn't decoded thirty times.
- **Rate.** 24p and 25p play at 23.976 frame for frame. Music taken from the same 25p file is slowed with it, pitch kept. Other rates drop frames. Interlaced sources go through their fields, which drops more evenly.
- **Encode.** CRF 17, peak 15 Mbit/s with a 15 Mbit buffer, closed one-second GOPs, up to three B-frames that nothing refers to, four slices, level 4.1. Noise at the peak comes to about 16 Mbit/s with the sound and transport stream.
- **Sound.** Decoded once from `start`, or from where the picture really starts when that's its own sound, through the pipeline's track mapping, folded to stereo, limited to -1.5 dBFS, scaled by `volume`, 0.4 s fade in, 2 s fade out before the loop point or the end of the music, whichever is first.

`Tests/LacquerTests/MenuMotionTests.swift` has a model of the player's buffers (`ClipModel`). It reads a clip's packets and fails when a frame arrives after its decode time, a buffer overflows, PCR and arrival times differ, or packets come faster than 48 Mbit/s. It runs on a synthetic minute at the peak rate and on clips authored from noisy moving video. `Scripts/menu-check/motion_check.sh LACQUER OUT_DIR` authors a whole disc with `--menu-demo --menu-motion` and checks the clip and its navigation.

## Contract notes for the designer

- `setSubtitles` buttons are rejected when the film has no subtitle track, `playChapter(n)` when n is past the last chapter, and `playExtra(n)` when the disc has no extra n. `MenuContent.extras` holds the extras that go on the disc, in title order.
- Each page's button images share one palette of 254 colours plus transparent. Entry 255 is never used, because players draw it as transparent. Pages with more colours are median-cut reduced, without dithering. Flat colours and clean alpha look best.
- Every state image must match its button's `rect` size, and the rect must lie inside 1920×1080. Fractional rects are rounded.
- `loopSeconds` above 0 loops the background clip. 0 or less plays a one-second clip and holds it with an infinite still (`--menu-demo --menu-loop 0`).
- Menus are always 1080p23.976, whatever the film's format.

## Verified

`Scripts/menu-check` drives a disc through libbluray 1.5.0's HDMV navigation (the code VLC uses). Build it with `Scripts/menu-check/build.sh` (needs `brew install libbluray`).

It checks any menu, not only the demo. When the headless CLI authors a menu it writes `<name>.menu.json` next to the disc. The map lists each page's playlist and default button, and for every button its id, rect, remote neighbours, action, and a hash of each state image, then the chapter times and each extra's playlist, name and length. Run `menu_check DISC --map <name>.menu.json`. For every page it checks:

- Entering the page draws exactly its buttons, with the default one selected.
- Every up/down/left/right edge moves the selection where the map says. A missing edge leaves it alone.
- Every button does what its action says. Play starts the film at 0 s in chapter 1. A chapter button starts its chapter at its time. A page button opens that page. Subtitles On/Off keep the menu up, and the film then plays with PG stream 1 shown or hidden.
- An extra's button starts its title from the beginning. When the extra ends, the page it was started from is back with that button selected. Top Menu from inside it opens the first page. Every extra has a button, and its playlist is as long as its source.
- After a chapter button and Top Menu, a title search for the film starts it from the beginning. After an extra's button and Top Menu, a title search for the extra ends on the first page.
- Top Menu from the film returns to the first page. The selection survives the menu loop restarting, or a still menu holds.

It makes no assumption about a page's clip, which can be a still or moving, silent or with sound, and can start over during any check.

libbluray doesn't export its player registers, so PSR10 can't be read. The harness reads the selection from the overlay instead. A draw's position names the button, and the FNV-1a of its palette indices names the state. The encoder records those hashes, so the match is exact rather than a guess from brightness.

Results: the demo menu and three designer styles (fullFrame, titleCard, typographic) pass, with 3 chapters (one scene page) and 8 chapters (two scene pages), as BDMV folders and as ISOs. So does a demo menu with a 23.976p film, subtitles, a 25p extra and a 59.94p extra, as a folder and as an ISO, with one extra started from two different pages.

`swift test` has byte-level tests for every writer. The MPLS writer reproduces tsMuxeR's film playlist byte for byte. `Scripts/e2e_test.sh` authors menu discs as folders and ISOs, mounts the ISOs, checks the streams, and runs the harness when it builds. Its cases run side by side, and `Scripts/e2e_test.sh extras_folder moving_menu` runs just those. A case that can't be judged prints SKIP and why, and the last lines count the skips: a designer's menu without buttons for the extras, or a moving background that doesn't move.

## Not verified

No hardware player has played these discs. These choices follow the spec as libbluray and tsMuxeR read it, but only a real player can confirm them:

- IG timing. Segment decode and presentation times assume 16 Mbit/s delivery, an 8 Mpixel/s object decode rate, and a plane clear of about 130 ms. libbluray ignores IG timestamps.
- `composition_timeout_pts` and `selection_timeout_pts` are set to the clip's end, not 0. The spec text on 0 wasn't available.
- A looping menu redraws its buttons when the clip restarts (the IG epoch starts again). libbluray keeps the selection, but a player may blink the buttons.
- Large pages. A page's IG display set must fit the 1 MiB coded-data buffer. The encoder measures it and retries with 127, 63, 31 and 15 colours, then refuses the page. The 1 MiB figure is from memory of the spec, not checked against it.
- Still menu video: no B-frames, CRF 16 with a 15 Mbit/s VBV, four slices, level 4.1, one-second GOPs.
- Moving menu video at the peak rate, and how long a player pauses at the loop point.

Test plan: burn a `--menu titleCard` ISO with 8 chapters to BD-R and try it on two or three players (a PS4/PS5 or Xbox and a standalone Sony or Panasonic). Check that the menu appears, the remote moves the selection, each button works, Top Menu works during the film, and the menu loop doesn't flicker. Put a 25p extra on it: check that it plays after a 23.976p menu and comes back to its button, and that Top Menu works during it.

## Files

`Sources/Lacquer/Menus/`: `HDMVMenuAuthor` (orchestration and navigation), `MenuClip` (each clip's picture and sound), `MenuMotionVideo` (the studio's preview), `IGSEncoder` (palette, RLE, ICS/PDS/ODS/END), `M2TSMuxer`, `ClipInfoWriter`, `PlaylistWriter`, `MovieObjectWriter`, `IndexWriter`, `UDFImageWriter`, `ByteWriter`, `MenuDemo`.

CLI: `--menu-demo` adds the demo menu, and `--menu-motion SECONDS` with it plays the film behind the main page from that point. `--extra PATH=NAME` adds an extra, `--menu-template FILE.json` takes a whole `MenuTemplate`, and `--chapters-file FILE` takes chapters with names. `--iso-from FOLDER --output X.iso` writes any BDMV folder as a UDF 2.50 image.
