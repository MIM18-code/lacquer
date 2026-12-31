Lacquer now has a command line, and it no longer marks a disc Done when the drive filled up partway through. If you use an earlier version, update: a disc made on a nearly full drive could be missing part of the film without any warning.

Command line
- `lacquer` does what the app does without opening a window, for scripts and AI agents. It can check films, make discs, preview menus, convert chapters and subtitles, make an image from a BDMV folder, check a finished disc and burn one.
- Every command has `--json` output and examples in `--help`. `lacquer commands --json` lists all the commands, options and exit codes.
- It never replaces a disc, and other files are only replaced with `--force`.
- Burning needs you to name the burner and add `--yes`. Without `--yes` it says what it would do and stops. Erasing a used BD-RE also needs `--erase`.
- `lacquer check` tells you whether a disc image or BDMV folder is complete.
- The command comes inside the app. To use it in Terminal, link it once:

```
sudo mkdir -p /usr/local/bin
sudo ln -s "/Applications/Lacquer.app/Contents/Resources/bin/lacquer" /usr/local/bin/lacquer
```

Fixes
- When a drive fills up while a disc is being written, the job now fails and says which drive to free up. Before, the disc was marked Done with part of the film missing.
- A disc image without a menu no longer hangs forever on a full drive.
- A film or extra that is still exporting when you open Lacquer keeps its place, menu and chapters. Before, it was dropped from the list or from its disc.
- One damaged entry in the saved list no longer empties the whole list. The good entries load, and Lacquer keeps a copy of the original.

Known limits
- No one has burned a disc with it yet, from the app or the command line. It has been tested with a stand-in burner and with macOS's disc recording up to the point where a real burner takes over. Start with a rewritable disc (BD-RE). If you try it, please say which burner and discs you used and what happened: https://github.com/MIM18-code/lacquer/issues
- The command line can read the app's list but can't change it, the app's settings or your saved menu designs.
- Burning a BDMV folder needs free space for a temporary disc image, about the size of the disc.
- libbluray, the library VLC uses, has checked the menus and discs, but no hardware player has played them yet. Test one disc on your player before a duplication run.
- It has been tested on macOS 26 only. It's built for macOS 13 and later.
- One audio track and one subtitle track for each film.
- No E-AC-3, TrueHD or DTS audio, because those formats need licences.
- No Intel build.

Files
- Lacquer-0.6.0-arm64.dmg: the app, signed and notarized.
- Lacquer-0.6.0-source.tar.gz: corresponding source for the app and the bundled FFmpeg, x264, zimg and tsMuxeR, with the build scripts.
- SHA256SUMS
