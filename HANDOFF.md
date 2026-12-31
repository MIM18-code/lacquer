# Handoff: 2026-12-24

The app is **Lacquer** (bundle ID `com.mindinmotion.lacquer`, repo `MIM18-code/lacquer`). It was "Blu-ray Compressor" until October 2026.

State of the project after the session that took it from a one-off build for a friend toward a public MindInMotion release. The May 2026 handoff (29 bug fixes, the UDF 2.50 ISO fix, dropping Intel) is in the baseline commit's copy of this file.

## Where it stands

**Published 2026-10-11:** Lacquer 0.2.0 beta (build 3), then 0.2.1 beta (build 4, tag `v0.2.1-beta` at f9a45db, DMG SHA-256 `0af8c03e86fff174f453cf71fb31f7cf95134a4126533c7081bd5f14502acd6b`), on github.com/MIM18-code/lacquer and mindinmotionsoftware.com. A second Codex review (personal account, gpt-6.1-sol) found 15 defects; all fixed for 0.2.1 (see reviews/codex-review-2-2026-10-11.md). Still owed: a burned disc on hardware players.

**Published 2026-11-12:** Lacquer 0.2.2 beta (build 5), a maintenance build that replaces 0.2.0 and 0.2.1 as the only published release. The repository's history was rewritten the same day, so commit hashes quoted earlier in this file and in the reviews no longer exist.

**Published 2026-12-03:** Lacquer 0.3.0 beta (build 6), the December polish pass.

**Published 2026-12-24:** Lacquer 0.4.0 beta (build 7), the menu studio pass below. Notes are in `docs/release-notes-0.4.0-beta.md`.

**0.5.0 beta (build 8), 2026-12-24:** disc burning, untried on a real burner. Notes are in `docs/release-notes-0.5.0-beta.md`.

**0.6.0 beta (build 9), 2026-12-31:** the command line, full-drive checks and a saved queue that loses less. Notes are in `docs/release-notes-0.6.0-beta.md`.

- Builds clean with `swift build -Xswiftc -warnings-as-errors`. The unit tests and the end-to-end gate (`Scripts/e2e_test.sh`) pass.
- `packaging/make_dmg.sh` produces a Developer ID signed, notarized and stapled DMG (Apple accepted it with the `backlot-notary` profile).

## December 2026: burning

`Sources/Lacquer/Burn`. `AppleBurnEngine` drives DiscRecording; `ImageTrackProducer` hands it the ISO's 2048-byte sectors, with the track values Apple's own data tracks use, and compares what the engine reads back. `hdiutil burn` wasn't used because it can add a partition map or rebuild the file system. `BurnModel` holds the states and knows only the `BurnEngine` protocol; `SampleBurnEngine` stands in for a burner in tests and `--snapshot --only burn`.

Tested without hardware: every sector the producer hands over against the file, the track through DiscRecording's own production rehearsal, the image checks, and each state with the stand-in burner.

## October 2026: packaging and pipeline

**Packaging** (`packaging/`, done by a subagent):
- Static ffmpeg/ffprobe 9.0.2 built from pinned sources with only libx264 and zimg. That replaces Homebrew's ffmpeg 8.1 and its 16 dylibs (x265, AV1, VPX, Opus, LAME, OpenSSL…).
- tsMuxeR 2.7.0 pinned by hash. Developer ID signing with hardened runtime, notarization, stapling, `SHA256SUMS`, and a GPL source archive.
- `LICENSE` (GPL-3.0) and `THIRD_PARTY_NOTICES.md`. The runtime builds in `~/Library/Caches/lacquer-runtime-build` because FFmpeg's configure breaks on the repo path's spaces.

**Architecture:** the encode moved out of the UI class into `EncodePipeline` (no UI, cancellable). `EncodePlan` computes bitrate, size and warnings without running anything, so the queue can show problems before a job starts. The app and the headless CLI (`--headless`) both drive the pipeline.

**Bugs fixed:**
- Every 1080i preset failed on ffmpeg 9: `-top 1` is no longer accepted as an encoder option. Removed; the field order comes from x264's `tff=1` and the filter chain. The e2e test checks `field_order=tt`.
- Six discrete mono tracks (Resolve/Premiere's 5.1 export) produced a mono disc, because only one stream was ever mapped. Now they're joined into 5.1 (SMPTE or film order) or stereo.
- Every file defaulted to 1080p23.976, so 25p and 29.97p masters silently dropped frames. The format now follows the source, and mismatches warn.
- No way to stop a job, and quitting left ffmpeg running (macOS doesn't kill child processes). `ProcessRunner` now terminates on task cancel and on app quit.
- Settings were snapshotted when a file was dropped, so later sidebar changes silently didn't apply. Pending jobs now read the current settings, with per-job overrides for format, audio and subtitles.
- Several failures only surfaced at the mux, after hours of encoding: a read-only source folder, a full disk, a `"` in the filename. All are now checked or fixed up before encoding.
- Failed jobs couldn't be retried. HDR sources came out washed out. SD sources kept the BT.601 matrix. Non-UTF-8 SRTs produced garbage subtitles.

**Added:**
- Output folder choice, settings saved between launches, and a time-left estimate.
- Open With and drops on the Dock icon.
- An About panel with license credits and an ISO volume label.
- A silent track for sources without audio, and the Mac kept awake during the queue.

## Review findings, October 2026

A Codex review on the work account confirmed four more defects before its credits ran out: anamorphic squeeze, lost audio start offsets, cover art taken as video, and short clips failing the size check. All four are fixed, with unit and e2e regressions. Details are in `reviews/codex-review-2026-10-11.md`. That review never reached the packaging scripts.

ffmpeg prints "corrupt input packet" on every tsMuxeR M2TS. This is a false alarm: decoded frames are bit-identical to the source H.264. Don't chase it.

## Menu studio pass 2026-12

Merged in PR #2, released as 0.4.0 beta. A new window, a menu studio, a chapter editor and extras.

**What's new**

- **Window:** discs on the left, the chosen disc on the right in four tabs (Disc, Chapters, Menu, Extras). A capacity bar shows what fills the disc, and warnings carry a button that fixes them. Undo covers every change to a disc and the settings all discs share.
- **Menu studio:** three more styles (Marquee, Sidebar, Poster), fonts, colors, title art, dragging with snapping inside the title-safe area, button wording, six other languages, saved designs, and Try It with an on-screen remote that follows the same navigation the disc gets.
- **Menus on disc:** moving backgrounds with a dissolve at the loop point, menu music, extras pages, and extras that come back to the page they were started from.
- **Chapters:** marks made while the film plays, names, a menu frame for each, and import from pasted times, Resolve EDL, Premiere CSV or the file's own chapters.
- **Files that aren't there yet:** an extra on a drive that isn't connected stays with its disc, with a warning, and comes back when it's added again or Lacquer is opened with the drive connected. Subtitles on such a drive stay too, and the disc won't start without them. The queue waits for extras that are still being read.
- **CLI:** `--extra`, `--menu-template`, `--chapters-file`.

**Bugs found on the way and fixed**

- Picture and sound drifted apart when a source's sound starts before its picture.
- A chapter mark could land one tick before its keyframe, so the player started on the frame before.
- Menu stills taken from untagged HD masters were read as BT.601 and came out with shifted reds and greens.
- Sound that leads the picture came out late when a track the disc doesn't use starts even earlier, because ffmpeg counts time from the earliest stream in the file.
- The player's own title search started the film at the scene picked last, and sent an extra back to the button that had played it last. Titles now clear what a button asked for.
- tsMuxeR gives up at the first thing in an .srt it doesn't expect, and only after the encode. Lacquer now reads .srt and .vtt itself, writes a plain .srt for tsMuxeR, and refuses a time it can't read when the file is added.
- A menu the writer couldn't write was only refused after the encode. The menu check now rehearses all of it, graphics, background and sound, before the film starts.

**Not verified**

- No hardware player has played these menus. libbluray opens every page, button and extra (`Scripts/e2e_test.sh`), which is the best check available on a Mac.
- macOS 13. The code compiles against it with no newer calls, but it has only run on macOS 26.
- Dropping files onto the window, and VoiceOver.

**Known limits**

- Subtitles and a file's own chapters are timed from the start of the file. If the picture starts later than that, both are late by the difference. The 0.3.0 beta does the same.
- The size estimate counts one menu page too many for a single extra with a short name.
- There's no check for a disc that comes close to 999 menu pages and extras together.

## Layout

| File | Role |
|---|---|
| `EncodePipeline.swift` | `EncodeRequest`, `EncodePlan` (warnings, fit, size, what fills the disc), `OutputNaming`, `SubtitlePrep`, the run itself |
| `BluRayEncoder.swift` | Bitrate math, `videoFilterChain`, `x264Params`, `audioArguments` (pure, unit-tested) and the ffmpeg runs |
| `BDMVAuthor.swift` | tsMuxeR meta files, BDMV / ISO / M2TS authoring, extras, output size checks |
| `MuxCheck.swift` | Whether all of a disc reached the drive. tsMuxeR ignores failed writes and exits 0 |
| `MediaProbe.swift` | ffprobe parsing, `AudioStreamPicker.bestSource` |
| `Models.swift` | Standards (`suggested`, `rateNote`), settings, audio sources, jobs |
| `DiscContent.swift` | `DiscExtra`, `DiscChapter`: what a disc holds besides the film |
| `ProcessRunner.swift` | Non-blocking subprocess runner with cancel and kill-all |
| `EncodeCoordinator.swift` | Queue state, selection, undo, saving and restoring |
| `ContentView.swift` | The window: disc list, workspace, activity log |
| `Workspace/Disc*.swift`, `PlanFixes.swift` | Disc list, header and tabs, the Disc tab with its capacity bar and one-click fixes |
| `Workspace/Chapters*.swift`, `ChapterImport.swift` | Chapters tab: marking, naming, timeline, keys, pasted lists and marker files |
| `Workspace/FilmPlayer.swift`, `FilmStills.swift` | Playback (AVFoundation, or ffmpeg frames for what it can't open) and stills |
| `Workspace/ExtrasEditor.swift` | Extras tab |
| `Menus/DiscMenu.swift` | Contract between menu design and the HDMV author |
| `Menus/Studio/*`, `MenuStudio.swift` | Menu studio: style gallery, inspector, drag preview, Try It remote, saved designs |
| `Menus/MenuTemplate.swift`, `MenuStyle.swift`, `MenuPlanner.swift`, `MenuRenderer.swift`, `MenuPalette.swift` | The design, the six styles, layout and remote navigation, drawing, 255-colour limiting |
| `Menus/MenuClip.swift`, `MenuMotionVideo.swift`, `M2TSMuxer.swift` | Still and moving menu clips with sound |
| `Menus/HDMVMenuAuthor.swift`, `IGSEncoder.swift`, `MovieObjectWriter.swift`, `IndexWriter.swift`, `PlaylistWriter.swift`, `UDFImageWriter.swift` | Disc navigation and the UDF 2.50 image. See `docs/menus-backend.md` |
| `CLI/CommandTable.swift`, `CommandLineTool.swift`, `DiscCommands.swift`, `BurnCommands.swift` | The `lacquer` command line |
| `HeadlessCLI.swift` | `--headless` mode |
| `Snapshot.swift`, `SnapshotFilm.swift` | `--snapshot DIR [--only PREFIX]`: draws every screen with sample discs, light and dark, without screen access. Fixed settings in a scratch defaults suite; never touches the user's queue or preferences. README and site screenshots come from here |
| `Notifier.swift` | End-of-queue notification and Dock badge, only from an .app bundle |
| `Tests/`, `Scripts/e2e_test.sh`, `Scripts/menu-check` | Unit tests, real encodes, and discs driven through libbluray |
| `packaging/` | Runtime build, signing, DMG, notarization; names in `app.env` |

## Polish pass 2026-12 (released as 0.3.0 beta)

Kept for the reasons behind it. The menu studio pass above replaced the rows, sidebar and menu designer described here. UI, coordinator and Snapshot only; the pipeline, writers, menu planner and renderer are untouched. Tests: 96 before, 110 after (Notifier message builder and bundle gate, SavedJob round trip and audio fallback, a save-then-restore through two coordinators with real ffprobe, queue-file write gating, offline-drive entries kept, Stop confirmed for a disc that has since finished, Quit after Stop).

**What changed**

- Lacquer red (`LacquerStyle.accent`, #B0252A light, #E04848 dark) tints the main window and the menu designer. No system blue is left in the queue.
- Toolbar buttons are labeled. Start is a filled red button in the toolbar (a drawn `PrimaryButtonStyle`, because the toolbar draws `.borderedProminent` as a plain button) and a prominent button at the end of the footer, disabled with a reason when nothing can start.
- Queue rows: 14 pt filename, an output tag, the shared 6 pt capsule bar, a one-line summary, and a chevron (or a click on the summary) that opens the format, audio, subtitle and menu controls. The running row has a tinted card, percent, stage, and a ticking "About … left · Elapsed …" line. Failures and warnings are tinted callouts; a failed row has Retry and Show Log in its callout. Rows have a context menu. Finished rows link their output, with the size for ISO and M2TS.
- Footer: "1 encoding · 2 waiting · 1 failed · … to write", failed and won't-fit counts in red. The window subtitle says when discs failed.
- Empty queue: a dashed drop zone that turns red on hover and says "Release to add".
- Sidebar: caption footnotes, the two-pass note under its switch, new copy for Output, Format, AC-3 and Chapters. "Stops" is "Chapters", "Write" is "Output". The per-disc note sits in a bar under the form when the queue isn't empty.
- Menu designer: dark stage in both appearances, a checkmark Play row, Done in a bottom bar. In M2TS mode a row's Menu cell says menus need a BDMV folder or ISO (the menu stays on the job).
- A notification when the queue ends ("Disc ready: Night Ferry", "3 discs done, 1 failed"), only from a bundled app and only when Lacquer isn't in front. The Dock badge counts discs left, then failures until the app is activated.
- Stop (toolbar, footer, ⌘.) asks "Stop and delete the partial disc?" past 5%, Keep Encoding as default. Quit keeps its own confirmation.
- The queue is saved to `~/Library/Application Support/Lacquer/queue.json` and restored at launch (change 16). Finished discs aren't saved; a disc that was encoding at quit or crash comes back waiting; missing masters are listed in one alert. Restored discs appear together once every probe is done; Start waits and files added meanwhile go in after them. Nothing is written until the saved queue has been read (or found absent), so a launch without tools can't empty it. A master on an unmounted `/Volumes/<name>` drive stays in the file for a later launch; one on a mounted disk that's gone is dropped.
- `--snapshot` renders the real titlebar and toolbar, uses fixed settings in `com.mindinmotion.lacquer.snapshot`, and asks AppKit for the active-window look through private `NSWindow` hooks (snapshot only, skipped when absent) so controls draw in their real colours.

**Spec deviations**

- Rows with warnings don't start open. Callouts show whether a row is open or closed, so closing hides nothing, and this is what lets the sample queue fit at 1180×820 (change 4 asked for both, and both can't hold).
- The sample queue can't show "won't fit": blocking needs a film of about 31 hours on BD-25. The Festival Reel sample is now 6:10:00, which gives a caution callout and an orange bar instead.
- "Match each master (recommended)" truncated in the 310 pt sidebar; the pop-up keeps "Match each master".
- The done row's header folder icon was dropped; the output link and the context menu reveal it.
- Change 16 saves a running job (as pending) instead of skipping it, so the "comes back after a crash" rule can hold.

**Dropped** (see the spec's table): the disc gauge, live menu thumbnails, per-job disc size and chapters, disc title, test encodes, drag to reorder, error-type actions, Activity panel work, undo for Remove, VoiceOver progress announcements, ETA smoothing, free-space check, recent folders, sheen rotation.

**Not verified**

- The notification and the ⌘. confirmation in a running bundled app: both need someone to press Start. An ad-hoc bundled build showed the red Start in the real toolbar and restored its queue after a kill and relaunch.

## Added in 0.6.0 beta

- A drive that fills during the mux no longer gives a finished-looking disc with the end missing (`MuxCheck.swift`).
- The saved queue keeps a disc whose master can't be read yet, reads every entry on its own, and copies a file it can't fully read to `queue.unreadable.json` before replacing it.
- An ISO without a menu no longer hangs on a full drive. tsMuxeR waits for good for the image to reach its full size, so `BDMVAuthor.waitUntilStuck` stops it once the image has stood still for 10 seconds and a megabyte can't be written beside it.
- An extra whose file is there but can't be read yet, because it's still exporting, stays saved with its disc.
- **The command line** (`Sources/Lacquer/CLI`, `packaging/lacquer`): `lacquer COMMAND` for everything the app does but its own list, settings and saved designs, which an open window would save over. `CommandTable.swift` is the one list of commands and options; parsing, `--help` and `lacquer commands --json` all read it. A disc is an `EncodeJob` with `EncodeSettings`, as in the window, and burning goes through `BurnModel`. The launcher is a script, so the app's signature seals it as a resource. `--headless` is unchanged.

## Still owed

1. **Name clearance.** A web search found no software called Lacquer; a USPTO TSDR search in classes 9 and 42 hasn't been done.
2. **Hardware test.** Burning (`Sources/Lacquer/Burn`) has never met a real burner: there was none when it was written. Try a BD-RE first, then a BD-R, with checking on. Watch for the state names and percentages DiscRecording reports for BD media, whether the disc ejects, and whether the next copy starts. Then burn a BD-R from each output mode and play it on at least two standalone players. Check chapters, subtitles (PGS render quality hasn't been looked at on a TV), 1080i29.97 PsF cadence, and audio sync over a full feature.
3. **Real HDR footage.** The tonemap chain is verified on synthetic HLG only.
4. **App icon:** drawn by `packaging/icon/make_icon.py` (writes `packaging/AppIcon.icns`). A designer pass would help, but it's usable.

Release steps: bump `app.env`, build the DMG and source archive, and put ``SHA-256: `<hash>` `` at the end of the notes so mindinmotionsoftware.com picks it up.

## Roadmap

- Several audio and subtitle tracks (commentary, a second language), and a setup page in the menu to pick them.
- LPCM 5.1/7.1 audio as a lossless option.
- Duplicate a disc in the list.
- Two-pass progress weighting is per stage, not per CPU time.
