Lacquer 0.5.0 beta

Lacquer can now burn the disc. This part hasn't been tried on a real burner yet, so start with a rewritable disc (BD-RE), which you can erase if something goes wrong.

Burning
- Burn a finished disc from the Disc tab, or choose File > Burn a Disc for any .iso file or folder that holds BDMV.
- Writes to BD-R and BD-RE, 25 GB and 50 GB, with any burner macOS supports.
- Each disc is read back and compared with the image. You can turn this off.
- Make several copies. Put in the next blank disc and the next one starts.
- An incomplete image, a disc that's too small or a used BD-R is refused before anything is written. Lacquer asks before it erases a BD-RE.
- You can keep working on other films while a disc burns.

Known limits
- No one has burned a disc with it yet. It has been tested with a stand-in burner and with macOS's disc recording up to the point where a real burner takes over. If you try it, please say which burner and discs you used and what happened: https://github.com/MIM18-code/lacquer/issues
- Burning a BDMV folder needs free space for a temporary disc image, about the size of the disc.
- libbluray, the library VLC uses, has checked the menus and discs, but no hardware player has played them yet. Test one disc on your player before a duplication run.
- It has been tested on macOS 26 only. It's built for macOS 13 and later.
- One audio track and one subtitle track for each film.
- No E-AC-3, TrueHD or DTS audio, because those formats need licences.
- No Intel build.

Files
- Lacquer-0.5.0-arm64.dmg: the app, signed and notarized.
- Lacquer-0.5.0-source.tar.gz: corresponding source for the app and the bundled FFmpeg, x264, zimg and tsMuxeR, with the build scripts.
- SHA256SUMS
