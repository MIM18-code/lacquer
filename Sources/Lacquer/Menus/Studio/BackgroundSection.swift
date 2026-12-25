import SwiftUI

/// The picture behind the menu, how dark it is, and what plays with it.
struct BackgroundSection: View {
    @ObservedObject var model: StudioModel
    let job: EncodeJob
    let template: MenuTemplate
    let edits: MenuEdits

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var suggestions: [Double] = []
    @State private var isLooking = true
    /// Length of the other video and the music file, by path.
    @State private var lengths: [String: Double] = [:]
    /// What each kind was last set to, so switching back finds it again.
    @State private var lastFilmTime: Double?
    @State private var lastImage: String?
    @State private var lastVideo: (path: String, start: Double)?

    private enum Kind: Hashable { case frame, clip, image, video }
    private enum MusicKind: Hashable { case none, background, file }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                InspectorHeading("Picture")
                Picker("Picture", selection: kind) {
                    Text("Frame").tag(Kind.frame).help("A still from the film")
                    Text("Clip").tag(Kind.clip).help("A stretch of the film, looping")
                    Text("Image").tag(Kind.image).help("Poster art or any picture")
                    Text("Video").tag(Kind.video).help("Another video, looping")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                details
            }
            SliderRow(title: "Darken", readout: template.look.shade == 1 ? "Style default"
                          : "\(Int((template.look.shade / MenuLook.shadeRange.upperBound * 100).rounded()))%",
                      value: edits.binding(\.look.shade, "Change Shade", merging: "shade"), range: MenuLook.shadeRange,
                      isChanged: template.look.shade != 1,
                      help: "How much the picture is darkened so the text reads") {
                edits.change("Reset Shade") { $0.look.shade = 1 }
            }
            Divider()
            sound
        }
        .task(id: job.inputURL) {
            guard let ffmpeg = coordinator.tools?.ffmpeg else { return }
            suggestions = await FrameSuggestions.times(film: job.inputURL, info: job.mediaInfo, ffmpeg: ffmpeg,
                                                       canTonemap: coordinator.capabilities.canTonemapHDR)
            isLooking = false
        }
        .task(id: otherFiles) { await measure() }
    }

    // MARK: Picture

    @ViewBuilder
    private var details: some View {
        switch template.background {
        case .filmFrame(let seconds):
            TimeRow(title: "Frame at", seconds: time(seconds) { .filmFrame(seconds: $0) }, duration: job.mediaInfo.pictureDuration)
            frames(current: seconds) { .filmFrame(seconds: $0) }
        case .filmClip(let start):
            TimeRow(title: "Starts at", seconds: time(start) { .filmClip(start: $0) }, duration: job.mediaInfo.pictureDuration)
            loopLength
            frames(current: start) { .filmClip(start: $0) }
        case .imageFile(let path):
            FileRow(path: path, isMissing: isMissing(.background), onChoose: chooseImage)
        case .videoFile(let path, let start):
            FileRow(path: path, isMissing: isMissing(.background), onChoose: chooseVideo)
            if let length = lengths[path], length > 1 {
                TimeRow(title: "Starts at", seconds: time(start) { .videoFile(path: path, start: $0) }, duration: length)
            }
            loopLength
        }
    }

    private var loopLength: some View {
        SliderRow(title: "Loop length", readout: "\(Int(template.clampedLoopSeconds.rounded())) s",
                  value: edits.binding(\.loopSeconds, "Change Loop Length", merging: "loop"), range: MenuTemplate.loopRange,
                  help: "How long it plays before it starts over")
    }

    private func time(_ seconds: Double, _ make: @escaping (Double) -> MenuBackground) -> Binding<Double> {
        Binding { seconds } set: { new in
            edits.change("Change Background", merging: "background") { $0.background = make(new.rounded(.down)) }
        }
    }

    @ViewBuilder
    private func frames(current: Double, _ make: @escaping (Double) -> MenuBackground) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("From the film").foregroundStyle(.secondary)
            if suggestions.isEmpty {
                InspectorNote(isLooking ? "Looking for good frames…" : "No frames could be read from the film.")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(suggestions, id: \.self) { t in
                        let selected = abs(t - current) < 1
                        Button { edits.change("Change Background") { $0.background = make(t) } } label: {
                            FilmStill(film: job.inputURL, info: job.mediaInfo, seconds: t,
                                      pixelWidth: FrameSuggestions.stillWidth, cornerRadius: 4)
                                .padding(2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(selected ? LacquerStyle.accent : .clear, lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Use the frame at \(MenuWords.clock(t))")
                        .accessibilityLabel("Frame at \(MenuWords.clock(t))")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var currentKind: Kind {
        switch template.background {
        case .filmFrame: return .frame
        case .filmClip: return .clip
        case .imageFile: return .image
        case .videoFile: return .video
        }
    }

    private var kind: Binding<Kind> {
        Binding { currentKind } set: { new in
            guard new != currentKind else { return }
            switch template.background {
            case .filmFrame(let s), .filmClip(let s): lastFilmTime = s
            case .imageFile(let path): lastImage = path
            case .videoFile(let path, let start): lastVideo = (path, start)
            }
            let filmTime = lastFilmTime ?? (job.mediaInfo.pictureDuration * 0.25).rounded()
            switch new {
            case .frame: set(.filmFrame(seconds: filmTime))
            case .clip: set(.filmClip(start: filmTime))
            case .image: if let lastImage { set(.imageFile(path: lastImage)) } else { chooseImage() }
            case .video: if let lastVideo { set(.videoFile(path: lastVideo.path, start: lastVideo.start)) } else { chooseVideo() }
            }
        }
    }

    private func set(_ background: MenuBackground) {
        edits.change("Change Background") { $0.setBackground(background) }
    }

    private func chooseImage() {
        guard let url = StudioFiles.choose([.image], message: "Choose a picture for the background.") else { return }
        edits.use(url, "Change Background") { $0.setBackground(.imageFile(path: url.path)) }
    }

    private func chooseVideo() {
        guard let url = StudioFiles.choose([.movie], message: "Choose a video for the background.") else { return }
        edits.use(url, "Change Background") { $0.setBackground(.videoFile(path: url.path, start: 0)) }
    }

    private func isMissing(_ use: MenuFile.Use) -> Bool { model.missing.contains { $0.use == use } }

    // MARK: Sound

    private var sound: some View {
        VStack(alignment: .leading, spacing: 10) {
            InspectorHeading("Music")
            Picker("Music", selection: musicKind) {
                Text("None").tag(MusicKind.none)
                Text("Picture's Own").tag(MusicKind.background).help("The sound that goes with the clip or video")
                Text("File").tag(MusicKind.file)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch template.music {
            case .none:
                InspectorNote("The menu is silent.")
            case .background:
                if !template.background.moves { InspectorNote("A still picture has no sound. Use a clip or a video, or choose a file.") }
                volume
            case .file(let path, let start):
                FileRow(path: path, isMissing: isMissing(.music), onChoose: chooseMusic)
                if let length = lengths[path], length > 1 {
                    TimeRow(title: "Starts at", seconds: Binding { start } set: { new in
                        edits.change("Change Music", merging: "music") { $0.music = .file(path: path, start: new.rounded(.down)) }
                    }, duration: length)
                }
                if !template.background.moves { loopLength }
                volume
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { [.audio, .video].contains(StudioFiles.kind(of: $0)) }) else { return false }
            edits.use(url, "Change Music") { $0.music = .file(path: url.path, start: 0) }
            return true
        }
    }

    private var volume: some View {
        SliderRow(title: "Volume", readout: "\(Int((template.musicVolume * 100).rounded()))%",
                  value: edits.binding(\.musicVolume, "Change Volume", merging: "volume"), range: 0...1)
    }

    private var currentMusic: MusicKind {
        switch template.music {
        case .none: return .none
        case .background: return .background
        case .file: return .file
        }
    }

    private var musicKind: Binding<MusicKind> {
        Binding { currentMusic } set: { new in
            guard new != currentMusic else { return }
            switch new {
            case .none: edits.change("Remove Music") { $0.music = .none }
            case .background:
                guard template.background.moves else {
                    model.say("A still picture has no sound of its own. Pick Clip or Video first.", isProblem: true)
                    return
                }
                edits.change("Change Music") { $0.music = .background }
            case .file: chooseMusic()
            }
        }
    }

    private func chooseMusic() {
        guard let url = StudioFiles.choose([.audio, .movie], message: "Choose music for the menu. A video's sound works too.") else { return }
        edits.use(url, "Change Music") { $0.music = .file(path: url.path, start: 0) }
    }

    // MARK: Lengths

    private var otherFiles: [String] {
        MenuFile.used(in: template, film: job.inputURL).filter { $0.use == .background || $0.use == .music }.map(\.path)
    }

    private func measure() async {
        guard let ffmpeg = coordinator.tools?.ffmpeg else { return }
        let renderer = MenuDrawing.renderer(for: MenuInputs(job: job, template: template, coordinator: coordinator), ffmpeg: ffmpeg)
        for path in otherFiles where lengths[path] == nil {
            if let length = await renderer.duration(of: URL(fileURLWithPath: path)) { lengths[path] = length }
        }
    }
}
