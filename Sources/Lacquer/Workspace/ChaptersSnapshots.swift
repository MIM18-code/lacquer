import SwiftUI

/// The chapter editor's pictures for `--snapshot`.
@MainActor
enum ChaptersSnapshots {
    private static let normal = NSSize(width: 1000, height: 700)
    /// What the smallest window leaves beside the disc list at its widest.
    private static let smallest = NSSize(width: 679, height: 560)

    static var scenes: [Snapshot.Scene] {
        [
            Snapshot.Scene(name: "chapters", size: normal, setup: named, content: editor(at: 1846)),
            Snapshot.Scene(name: "chapters-min", size: smallest, setup: named, content: editor(at: 1846)),
            Snapshot.Scene(name: "chapters-wide", size: NSSize(width: 1500, height: 940), setup: named, content: editor(at: 3000, zoom: 4)),
            Snapshot.Scene(name: "chapters-following", size: normal, content: editor(at: 0)),
            Snapshot.Scene(name: "chapters-none", size: smallest, setup: {
                $0.jobs[2].mediaInfo.duration = 252
                $0.setChapters([], for: $0.jobs[2].id)
            }, content: editor(at: 0)),
            Snapshot.Scene(name: "chapters-running", size: normal, setup: { c in
                named(c)
                c.jobs[1].chapters = c.jobs[2].chapters
                c.selectedJobID = c.jobs[1].id
            }, content: editor(at: 900)),
            Snapshot.Scene(name: "chapters-notice", size: smallest, setup: named, content: editor(at: 1846) {
                $0.player.seek(to: 1770.2)
                $0.add()
            }),
            Snapshot.Scene(name: "chapters-import", size: NSSize(width: 700, height: 528), setup: named, content: importing("""
                TITLE: Night Ferry
                FCM: NON-DROP FRAME

                001  001      V     C        01:00:00:00 01:00:00:01 01:00:00:00 01:00:00:01
                 |C:ResolveColorBlue |M:Opening |D:1

                002  001      V     C        01:06:30:00 01:06:30:01 01:06:30:00 01:06:30:01
                 |C:ResolveColorBlue |M:The Harbor |D:1

                003  001      V     C        01:14:02:75 01:14:02:76 01:14:02:75 01:14:02:76
                 |C:ResolveColorBlue |M:Casting Off |D:1

                004  001      V     C        01:21:44:10 01:21:44:11 01:21:44:10 01:21:44:11
                 |C:ResolveColorRed |M:Open Water |D:1

                005  001      V     C        02:40:00:00 02:40:00:01 02:40:00:00 02:40:00:01
                 |C:ResolveColorBlue |M:End |D:1
                """)),
            Snapshot.Scene(name: "chapters-import-empty", size: NSSize(width: 700, height: 528), content: importing("")),
            Snapshot.Scene(name: "chapters-fill", size: NSSize(width: 360, height: 190), setup: { $0.jobs[2].mediaInfo.chapters = storyBeats },
                           content: panel { AnyView(ChaptersFillPanel(model: $0) {}) }),
            Snapshot.Scene(name: "chapters-keys", size: NSSize(width: 480, height: 300),
                           content: panel { _ in AnyView(ChaptersKeysPanel()) })
        ]
    }

    private static let storyBeats: [DiscChapter] = [
        (0, "Opening"), (312, "The Harbor"), (695, "Casting Off"), (1041, "Open Water"), (1408, "Below Deck"),
        (1770, "A Light to the North"), (2125, "The Second Engine"), (2466, "What Marta Saw From the Upper Rail"),
        (2810, "Storm"), (3190, ""), (3544, "The Rescue"), (3932, "Dawn"), (4315, "Landfall"), (4760, "Credits")
    ].map { DiscChapter(time: $0.0, name: $0.1) }

    private static func named(_ c: EncodeCoordinator) {
        var chapters = storyBeats
        chapters[8].frame = 2960
        c.setChapters(chapters, for: c.jobs[2].id)
    }

    private static func selected(_ c: EncodeCoordinator) -> EncodeJob { c.jobs.first { $0.id == c.selectedJobID }! }

    private static func editor(at time: Double, zoom: Double = 1,
                               then act: @escaping (ChaptersModel) -> Void = { _ in }) -> (EncodeCoordinator) -> AnyView {
        { c in
            let model = ChaptersModel(job: selected(c), coordinator: c)
            model.player.seek(to: time)
            // As wide as the strip will be, so zooming lands around the playhead.
            model.timeline.zoom(to: zoom, around: time)
            act(model)
            return AnyView(ChaptersWorkspace(model: model).environmentObject(c))
        }
    }

    private static func panel(_ view: @escaping (ChaptersModel) -> AnyView) -> (EncodeCoordinator) -> AnyView {
        { c in view(ChaptersModel(job: selected(c), coordinator: c)) }
    }

    private static func importing(_ text: String) -> (EncodeCoordinator) -> AnyView {
        panel { AnyView(ChaptersImportSheet(model: $0, text: text) {}) }
    }
}
