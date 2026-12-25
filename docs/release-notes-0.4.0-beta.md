Lacquer 0.4.0 beta

A new window, a menu studio, a chapter editor, and extras on the same disc. Discs waiting in a 0.3.0 queue come back with their menus and scene names.

Window
- Discs are listed on the left. The one you pick opens in four tabs: Disc, Chapters, Menu and Extras.
- A bar shows how full the disc is and what takes the room. Warnings come with a button that fixes them when there is one.
- Undo covers every change to a disc.

Menus
- Six styles, shown with your own film: Full Frame, Title Card, Typographic, Marquee, Sidebar and Poster.
- Drag the title and buttons on the preview. Change the fonts, colors and button wording, or use your title art.
- Backgrounds can move, and menus can have music.
- Button wording in English, Spanish, French, German, Italian, Portuguese or Japanese.
- Try It puts a remote next to the preview, so you can walk through the menu before you encode.
- Save a design and use it on every disc in the list.

Chapters
- Mark chapters while the film plays, name them, and choose the frame each one shows on the menu.
- Import a list from Resolve, Premiere, a CSV file or pasted timecodes, or use the chapters already in the file.

Extras
- Trailers, deleted scenes and interviews go on the same disc and play from the menu. Each keeps a format that suits its own frame rate.

Fixes
- Picture and sound no longer drift apart when a file's sound starts before its picture.
- A chapter starts on its own frame. It could start on the frame before.
- Menu pictures from HD masters with no color tags have the right reds and greens.
- A subtitle file with a time Lacquer can't read is refused when you add it. It used to fail after the whole encode.

Command line
- New options: --extra, --menu-template and --chapters-file.

Known limits
- libbluray, the library VLC uses, has checked the menus and discs, but no hardware player has played them yet. Burn one disc and test it on your player before a duplication run.
- Lacquer doesn't burn discs. It makes a BDMV folder or an ISO for Toast or another burning app.
- It has been tested on macOS 26 only. It's built for macOS 13 and later.
- One audio track and one subtitle track for each film.
- No E-AC-3, TrueHD or DTS audio, because those formats need licences.
- No Intel build.

Files
- Lacquer-0.4.0-arm64.dmg: the app, signed and notarized.
- Lacquer-0.4.0-source.tar.gz: corresponding source for the app and the bundled FFmpeg, x264, zimg and tsMuxeR, with the build scripts.
- SHA256SUMS
