import Foundation

/// Everything the filmmaker chooses about a disc menu. The renderer turns
/// this plus the film, its chapters, extras and subtitles into a `DiscMenu`.
/// Saved with the job, so every field is plain Codable data. Decoding fills
/// in defaults for missing fields: queues saved by older versions only have
/// the first few.
struct MenuTemplate: Codable, Equatable, Sendable {
    /// Big title text. Empty draws no title.
    var title: String = ""
    /// Optional line under the title: year, director, festival.
    var subtitle: String = ""
    var background: MenuBackground = .filmFrame(seconds: 0)
    var style: MenuStylePreset = .fullFrame
    /// Wanted buttons. Play is always present. The others only take effect
    /// when the disc allows them (2+ chapters, an .srt, an extra).
    var includeScenes: Bool = true
    var includeSubtitles: Bool = true
    var includeExtras: Bool = true
    var scenePages = ScenePageSettings()
    /// Scene names from before chapters had their own, by chapter. Only
    /// read: `DiscChapter.name` replaces them.
    var sceneNames: [String] = []
    /// Fonts, colours and title art, on top of the style's own.
    var look = MenuLook()
    /// Where the title and buttons were dragged to, relative to where the
    /// style puts them.
    var placement = MenuPlacement()
    var labels = MenuLabels()
    /// How long a moving background or music plays before it starts over.
    var loopSeconds: Double = 20
    var music: MenuMusic = .none
    /// 0...1
    var musicVolume: Double = 0.8

    static let loopRange: ClosedRange<Double> = 5...60
    /// A menu where nothing moves or sounds repeats its still this often.
    static let stillLoopSeconds: Double = 30

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MenuTemplate()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        title = try value(.title, d.title)
        subtitle = try value(.subtitle, d.subtitle)
        background = try value(.background, d.background)
        style = try value(.style, d.style)
        includeScenes = try value(.includeScenes, d.includeScenes)
        includeSubtitles = try value(.includeSubtitles, d.includeSubtitles)
        includeExtras = try value(.includeExtras, d.includeExtras)
        scenePages = try value(.scenePages, d.scenePages)
        sceneNames = try value(.sceneNames, d.sceneNames)
        look = try value(.look, d.look)
        placement = try value(.placement, d.placement)
        labels = try value(.labels, d.labels)
        loopSeconds = try value(.loopSeconds, d.loopSeconds)
        music = try value(.music, d.music)
        musicVolume = try value(.musicVolume, d.musicVolume)
    }

    /// The menu's clip has to loop: something in it moves or sounds.
    var loops: Bool { background.moves || music != .none }

    var clampedLoopSeconds: Double {
        min(max(loopSeconds.isFinite ? loopSeconds : 20, Self.loopRange.lowerBound), Self.loopRange.upperBound)
    }

    /// Name from before chapters carried their own, or "".
    func legacySceneName(_ chapter: Int) -> String {
        chapter < sceneNames.count ? sceneNames[chapter].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    /// What a scene tile says.
    func sceneName(_ chapter: Int, in chapters: [DiscChapter]) -> String {
        let own = chapters.indices.contains(chapter)
            ? chapters[chapter].name.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !own.isEmpty { return own }
        let legacy = legacySceneName(chapter)
        return legacy.isEmpty ? "\(labels.text(.scene)) \(chapter + 1)" : legacy
    }

    /// A starting template for a film: the file name as the title and a
    /// background frame a quarter of the way in, which is usually past the
    /// opening black and credits.
    static func suggested(forFilm film: URL, duration: Double?) -> MenuTemplate {
        var t = MenuTemplate()
        t.title = titleGuess(for: film)
        if let duration, duration > 4 {
            t.background = .filmFrame(seconds: (duration * 0.25).rounded())
        }
        return t
    }

    /// "Night_Ferry FINAL v12_ProRes.mov" → "Night Ferry": the file name
    /// without the export's housekeeping words at the end.
    static func titleGuess(for file: URL) -> String {
        let stem = file.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
        var words = stem.split(separator: " ").map(String.init)
        let technical = #"^(prores(hq|lt|422|4444)?|dnxhr|h\.?26[45]|hevc|uhd|4k|2k|2160p?|1080[pi]?|720p?|\d{2}(\.\d+)?(p|fps)|rec\.?709|r709|sdr|hdr|hlg|v\d+(\.\d+)?|5\.1|textless)$"#
        // Words a film could really be called; they only go when they're
        // shouted or sit before a technical one ("FINAL", "master v3").
        let ambiguous = #"^(final|master|export|hq|hd|422|4444|stereo|texted|-)$"#
        func matches(_ word: String, _ pattern: String) -> Bool {
            word.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var sawTechnical = false
        while words.count > 1, let last = words.last {
            if matches(last, technical) {
                sawTechnical = true
            } else if !(matches(last, ambiguous) && (sawTechnical || (last.count > 1 && last == last.uppercased() && stem != stem.uppercased()))) {
                break
            }
            words.removeLast()
        }
        return words.joined(separator: " ")
    }
}

enum MenuBackground: Codable, Equatable, Sendable {
    /// A still from the film at this time.
    case filmFrame(seconds: Double)
    /// An image the filmmaker supplies (poster art, a key frame).
    case imageFile(path: String)
    /// A stretch of the film from this time, looping.
    case filmClip(start: Double)
    /// Another video, looping: a drone shot, an After Effects background.
    case videoFile(path: String, start: Double)

    var moves: Bool {
        switch self {
        case .filmFrame, .imageFile: return false
        case .filmClip, .videoFile: return true
        }
    }
}

enum MenuMusic: Codable, Equatable, Sendable {
    case none
    /// The sound that goes with a moving background, from the same place.
    case background
    /// An audio file, or a video's sound.
    case file(path: String, start: Double)
}

/// Fonts, colours and title art. nil and 1 mean "as the style has it".
struct MenuLook: Codable, Equatable, Sendable {
    /// 0xRRGGBB
    var accent: UInt32?
    var text: UInt32?
    /// Installed font family names.
    var titleFont: String?
    var bodyFont: String?
    var titleScale: Double = 1
    /// How much the style darkens the picture behind the text: 0 leaves it
    /// alone, 1 is the style's own amount, 1.5 the most.
    var shade: Double = 1
    /// A transparent PNG shown in place of the title text.
    var titleArt: String?

    static let titleScaleRange: ClosedRange<Double> = 0.6...1.6
    static let shadeRange: ClosedRange<Double> = 0...1.5

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accent = try c.decodeIfPresent(UInt32.self, forKey: .accent)
        text = try c.decodeIfPresent(UInt32.self, forKey: .text)
        titleFont = try c.decodeIfPresent(String.self, forKey: .titleFont)
        bodyFont = try c.decodeIfPresent(String.self, forKey: .bodyFont)
        titleScale = try c.decodeIfPresent(Double.self, forKey: .titleScale) ?? 1
        shade = try c.decodeIfPresent(Double.self, forKey: .shade) ?? 1
        titleArt = try c.decodeIfPresent(String.self, forKey: .titleArt)
    }
}

/// Offsets from the style's own positions, in pixels on the 1920×1080 frame.
/// The planner keeps both groups inside the title-safe area whatever these say.
struct MenuPlacement: Codable, Equatable, Sendable {
    var titleX: Double = 0
    var titleY: Double = 0
    var buttonsX: Double = 0
    var buttonsY: Double = 0

    var isDefault: Bool { self == MenuPlacement() }
}

/// The words on the menu. A blank or missing entry uses the language's own.
struct MenuLabels: Codable, Equatable, Sendable {
    enum Key: String, Codable, CaseIterable, Sendable {
        case play, scenes, extras, subtitlesOn, subtitlesOff, mainMenu, previous, next, scene
    }

    enum Language: String, Codable, CaseIterable, Identifiable, Sendable {
        case english, spanish, french, german, italian, portuguese, japanese
        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .english: return "English"
            case .spanish: return "Spanish"
            case .french: return "French"
            case .german: return "German"
            case .italian: return "Italian"
            case .portuguese: return "Portuguese"
            case .japanese: return "Japanese"
            }
        }

        func word(_ key: Key) -> String {
            let row: [String]
            switch self {
            case .english: row = ["Play", "Scenes", "Extras", "Subtitles On", "Subtitles Off", "Main Menu", "Previous", "Next", "Scene"]
            case .spanish: row = ["Reproducir", "Escenas", "Extras", "Con subtítulos", "Sin subtítulos", "Menú principal", "Anterior", "Siguiente", "Escena"]
            case .french: row = ["Lecture", "Chapitres", "Bonus", "Avec sous-titres", "Sans sous-titres", "Menu principal", "Précédent", "Suivant", "Chapitre"]
            case .german: row = ["Film starten", "Kapitel", "Extras", "Untertitel an", "Untertitel aus", "Hauptmenü", "Zurück", "Weiter", "Kapitel"]
            case .italian: row = ["Riproduci", "Scene", "Extra", "Sottotitoli sì", "Sottotitoli no", "Menu principale", "Indietro", "Avanti", "Scena"]
            case .portuguese: row = ["Reproduzir", "Cenas", "Extras", "Com legendas", "Sem legendas", "Menu principal", "Anterior", "Próximo", "Cena"]
            case .japanese: row = ["本編再生", "チャプター", "特典映像", "字幕オン", "字幕オフ", "メインメニュー", "前へ", "次へ", "チャプター"]
            }
            return row[Key.allCases.firstIndex(of: key)!]
        }
    }

    var language: Language = .english
    /// The filmmaker's own wording, by `Key.rawValue`.
    var custom: [String: String] = [:]

    static let maxLength = 28

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decodeIfPresent(Language.self, forKey: .language) ?? .english
        custom = try c.decodeIfPresent([String: String].self, forKey: .custom) ?? [:]
    }

    func text(_ key: Key) -> String {
        let own = custom[key.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? language.word(key) : String(own.prefix(Self.maxLength))
    }

    mutating func set(_ text: String, for key: Key) {
        let kept = String(text.prefix(Self.maxLength))
        custom[key.rawValue] = kept.isEmpty ? nil : kept
    }
}

struct ScenePageSettings: Codable, Equatable, Sendable {
    /// Thumbnails per row, 2 or 3. Three is the most that keeps labels at
    /// 40 px or more.
    var columns: Int = 3
    /// Rows per page, 1 or 2.
    var rows: Int = 2
    /// Show "0:00" after the scene name.
    var showTimes: Bool = true

    static let columnRange = 2...3
    static let rowRange = 1...2

    var clamped: ScenePageSettings {
        ScenePageSettings(
            columns: min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound),
            rows: min(max(rows, Self.rowRange.lowerBound), Self.rowRange.upperBound),
            showTimes: showTimes
        )
    }

    var perPage: Int { clamped.columns * clamped.rows }
}

enum MenuStylePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case fullFrame
    case titleCard
    case typographic
    case marquee
    case sidebar
    case poster

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fullFrame: return "Full Frame"
        case .titleCard: return "Title Card"
        case .typographic: return "Typographic"
        case .marquee: return "Marquee"
        case .sidebar: return "Sidebar"
        case .poster: return "Poster"
        }
    }

    /// One line for the picker.
    var blurb: String {
        switch self {
        case .fullFrame: return "Your frame edge to edge, a quiet title low on the left. For films with a strong key image."
        case .titleCard: return "Widescreen still with a centered title card and buttons in the black bar below. For a classic festival-disc feel."
        case .typographic: return "Black page, big type, the frame faded in on the right. For films without one iconic image."
        case .marquee: return "Your frame edge to edge with a large centered title and a row of buttons under it. For events, concerts and comedy."
        case .sidebar: return "A dark panel on the left with the title and a column of buttons, the picture clear beside it. For discs with a lot on them."
        case .poster: return "Upright poster art on the right over a blurred copy of itself, title and buttons on the left. For one-sheet artwork."
        }
    }
}

// MARK: - Saved designs

/// A menu design kept for other discs: everything about how it looks and
/// what its buttons say, and nothing that belongs to one film.
struct MenuDesign: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var style: MenuStylePreset
    var look: MenuLook
    var placement: MenuPlacement
    var labels: MenuLabels
    var includeScenes: Bool
    var includeSubtitles: Bool
    var includeExtras: Bool
    var scenePages: ScenePageSettings

    /// Title art is one film's own title, so it stays behind.
    init(name: String, from template: MenuTemplate) {
        self.name = name
        style = template.style
        look = template.look
        look.titleArt = nil
        placement = template.placement
        labels = template.labels
        includeScenes = template.includeScenes
        includeSubtitles = template.includeSubtitles
        includeExtras = template.includeExtras
        scenePages = template.scenePages
    }

    /// The film keeps its title, subtitle, title art, background and music.
    func applied(to template: MenuTemplate) -> MenuTemplate {
        var t = template
        t.style = style
        t.look = look
        t.look.titleArt = template.look.titleArt
        t.placement = placement
        t.labels = labels
        t.includeScenes = includeScenes
        t.includeSubtitles = includeSubtitles
        t.includeExtras = includeExtras
        t.scenePages = scenePages
        return t
    }
}

// MARK: - Size

extension MenuTemplate {
    /// Roughly what the menu clips take on the disc: a moving main page at
    /// the menu encoder's peak rate, still pages at a fraction of it, plus
    /// graphics and sound.
    func estimatedBytes(chapters: Int, extras: Int) -> Int64 {
        let perPage = max(1, scenePages.perPage)
        let scenePageCount = includeScenes && chapters >= 2 ? (chapters + perPage - 1) / perPage : 0
        let extraPageCount = includeExtras && extras > 0 ? (extras + perPage - 1) / perPage : 0
        let seconds = loops ? clampedLoopSeconds : Self.stillLoopSeconds
        let main = (background.moves ? 16_000_000.0 : 2_000_000.0) / 8 * seconds + 1_000_000
        let still = 2_000_000.0 / 8 * seconds + 1_000_000
        return Int64(main + still * Double(scenePageCount + extraPageCount))
    }
}
