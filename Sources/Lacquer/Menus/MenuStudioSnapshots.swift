import SwiftUI

/// The menu studio's pictures for `--snapshot`.
@MainActor
enum MenuStudioSnapshots {
    /// The space under the tabs in the app's default window, and in its smallest.
    nonisolated private static let usual = NSSize(width: 1000, height: 728)
    nonisolated private static let smallest = NSSize(width: 740, height: 588)
    nonisolated private static var lightOnly: [(String, NSAppearance.Name)] { [("light", .aqua)] }
    nonisolated private static var darkOnly: [(String, NSAppearance.Name)] { [("dark", .darkAqua)] }

    static var scenes: [Snapshot.Scene] {
        [
            scene("studio-gallery", setup: { film($0, menu: nil) }),
            scene("studio-gallery-designs", appearances: darkOnly, setup: { film($0, menu: nil); saveDesigns($0) }),
            scene("studio-gallery-min", size: smallest, appearances: lightOnly, setup: { film($0, menu: nil) }),
            scene("studio-style", setup: { film($0); saveDesigns($0) }),
            scene("studio-background", StudioOpening(section: .background), setup: { film($0) { $0.background = .filmClip(start: 1533) } }),
            scene("studio-text", StudioOpening(section: .text, selection: .title), setup: {
                film($0) {
                    $0.look.titleFont = "Futura"
                    $0.look.titleScale = 1.2
                    $0.labels.set("Watch the Film", for: .play)
                }
            }),
            scene("studio-pages", StudioOpening(section: .pages, page: 1), setup: { film($0) }),
            scene("studio-try", StudioOpening(mode: .tryIt), setup: { film($0) }),
            scene("studio-try-scenes", StudioOpening(page: 2, mode: .tryIt), appearances: darkOnly, setup: { film($0) }),
            scene("studio-missing", StudioOpening(section: .background), setup: {
                film($0) {
                    $0.background = .imageFile(path: "/Volumes/ART/Night Ferry one-sheet.jpg")
                    $0.music = .file(path: "/Volumes/ART/Harbor theme.wav", start: 0)
                }
            }),
            scene("studio-no-chapters", StudioOpening(section: .pages), appearances: lightOnly, setup: {
                film($0)
                $0.jobs[index($0)].chapters = []
                $0.jobs[index($0)].extras = []
                $0.jobs[index($0)].subtitleURL = nil
            }),
            scene("studio-encoding", appearances: lightOnly, setup: { film($0); $0.jobs[index($0)].status = .running }),
            scene("studio-min", size: smallest, setup: { film($0) }),
            scene("studio-min-try", StudioOpening(mode: .tryIt), size: smallest, appearances: darkOnly, setup: { film($0) }),
            Snapshot.Scene(name: "studio-fonts", size: NSSize(width: 290, height: 408), settle: 2) { _ in
                AnyView(FontPicker(standard: "New York", family: .constant("Futura")).tint(LacquerStyle.accent))
            },
            Snapshot.Scene(name: "studio-posters", size: NSSize(width: 420, height: 200), appearances: lightOnly, settle: 2.5,
                           setup: { film($0) }) { c in
                AnyView(HStack {
                    MenuPoster(job: c.jobs[index(c)])
                    MenuPoster(job: c.jobs[4])
                }.padding().environmentObject(c))
            }
        ]
    }

    private static func scene(_ name: String, _ opening: StudioOpening = StudioOpening(), size: NSSize = usual,
                              appearances: [(String, NSAppearance.Name)] = Snapshot.both,
                              setup: @escaping (EncodeCoordinator) -> Void) -> Snapshot.Scene {
        Snapshot.Scene(name: name, size: size, appearances: appearances, settle: 3, setup: setup) { c in
            AnyView(MenuStudio(jobID: c.jobs[index(c)].id, opening: opening)
                .tint(LacquerStyle.accent)
                .background(Color(nsColor: .windowBackgroundColor))
                .environmentObject(c))
        }
    }

    /// The disc the pictures show: the feature, waiting, with everything on it.
    private static func index(_ c: EncodeCoordinator) -> Int { 1 }

    private static func film(_ c: EncodeCoordinator, menu change: ((inout MenuTemplate) -> Void)? = { _ in }) {
        var job = c.jobs[index(c)]
        job.status = .pending
        job.stage = .idle
        job.progress = 0
        job.startedOutputMode = nil
        job.startedStandard = nil
        job.subtitleURL = URL(fileURLWithPath: "/Films/Night Ferry.en.srt")
        let names = ["Harbor lights", "The last crossing", "Marta at the window", "Storm warning", "Below decks", "",
                     "The lighthouse", "Landfall", "What the captain knew", "Morning"]
        job.chapters = names.enumerated().map { DiscChapter(time: Double($0.offset) * 610, name: $0.element) }
        job.extras = [("Trailer", 0), ("Making the Crossing", 2), ("Deleted Scenes", 4)].map { (name: String, from: Int) in
            DiscExtra(url: URL(fileURLWithPath: "/Films/\(name).mov"), mediaInfo: c.jobs[from].mediaInfo, name: name)
        }
        if let change {
            var menu = MenuTemplate.suggested(forFilm: job.inputURL, duration: job.mediaInfo.duration)
            menu.subtitle = "2026  ·  Directed by Ana Ferreira"
            change(&menu)
            job.menu = menu
        } else {
            job.menu = nil
        }
        c.jobs[index(c)] = job
        c.selectedJobID = job.id
    }

    private static func saveDesigns(_ c: EncodeCoordinator) {
        var card = MenuTemplate()
        card.style = .titleCard
        card.look.accent = 0x7FB7D6
        _ = try? c.designs.save(card, as: "Festival")
        var type = MenuTemplate()
        type.style = .typographic
        type.look.accent = 0xE7C24B
        _ = try? c.designs.save(type, as: "Shorts programme")
    }
}
