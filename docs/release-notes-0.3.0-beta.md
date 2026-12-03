Lacquer 0.3.0 beta

A redesign of the window, a queue that comes back after you quit, and a notification when your discs are done. Nothing about how discs are made has changed since 0.2.2.

Window
- Start is a labeled button in the toolbar and at the bottom of the queue, in Lacquer red.
- Queue rows fold down to one summary line. A disc with a problem shows it in a colored box, and a failed disc has Retry and Show Log right there.
- The disc being encoded sits on its own card, with time left and time elapsed updating every second.
- An empty window is a drop zone for your masters.
- The menu designer previews your menu on a dark background, the way a TV shows it.

Queue
- The queue is saved. Quit with discs waiting and they come back the next time you open Lacquer, with their format, audio, subtitle and menu choices. A disc that was encoding when you quit starts over.
- A master on a drive that isn't connected stays in the saved queue, and Lacquer names it so you can plug the drive in.
- A notification when the queue finishes, if Lacquer isn't in front. The Dock icon counts the discs left.
- Stop asks first once an encode is past 5%, so a stray Command-period doesn't throw away an hour.
- The footer counts what's encoding, waiting, failed and won't fit, and the GB still to write.
- Finished discs link to their output in Finder, with the size of an ISO or M2TS.
- Right-click a disc for Show in Finder, Show Log, Show Source, Retry and Remove.
- M2TS output says menus need a BDMV folder or ISO instead of offering one.

Known limits
- libbluray, the library VLC uses, has checked the menus and discs, but no hardware player has played them yet. Burn one disc and test it on your player before a duplication run.
- No E-AC-3, TrueHD or DTS audio, because those formats need licences.
- No Intel build.

Files
- Lacquer-0.3.0-arm64.dmg: the app, signed and notarized.
- Lacquer-0.3.0-source.tar.gz: corresponding source for the app and the bundled FFmpeg, x264, zimg and tsMuxeR, with the build scripts.
- SHA256SUMS
