import AppKit
import SwiftUI

/// Down the strip: the ruler, the marks' flags, then the chapters.
private let flagTop: CGFloat = 20, laneTop: CGFloat = 32, laneBottom: CGFloat = 68

/// The whole film as a strip of chapters: click to go somewhere, drag a
/// mark to move it, scroll and pinch when zoomed in.
struct ChaptersTimeline: View {
    /// Which part of the film shows, and where a time falls in it.
    struct Scale: Equatable {
        let duration: Double
        var width: Double = 1
        private(set) var zoom: Double = 1
        /// Film time at the left edge.
        private(set) var start: Double = 0

        /// Room for the first and last mark's flags.
        static let inset: Double = 9

        init(duration: Double) { self.duration = max(duration, 0.001) }

        private var track: Double { max(1, width - 2 * Self.inset) }
        var span: Double { duration / zoom }
        /// Zoomed all the way in, ten seconds fill the strip.
        var maxZoom: Double { max(1, duration / 10) }
        var pointsPerSecond: Double { track / span }

        func x(_ time: Double) -> Double { Self.inset + (time - start) * pointsPerSecond }
        /// Always one that shows, so a drag past the edge stops there.
        func time(_ x: Double) -> Double { min(max(start, start + (x - Self.inset) / pointsPerSecond), start + span) }
        /// Counts the room for the flags, and a frame: moving the playhead
        /// lands on the start of one, which can be just off the edge.
        func shows(_ time: Double) -> Bool {
            let slack = max(Self.inset / pointsPerSecond, 0.05)
            return time >= start - slack && time <= start + span + slack
        }

        mutating func scroll(to newStart: Double) { start = min(max(0, newStart), duration - span) }

        /// Keeps `anchor` where it is on the strip.
        mutating func zoom(to value: Double, around anchor: Double) {
            let place = min(max(0, (anchor - start) / span), 1)
            zoom = min(max(1, value), maxZoom)
            scroll(to: anchor - place * span)
        }

        /// Turns the page when the playhead leaves it.
        mutating func reveal(_ time: Double) {
            if zoom > 1, !shows(time) { scroll(to: time - span * 0.1) }
        }

        /// Seconds between ruler labels, so they don't touch.
        var rulerStep: Int {
            let steps = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
            return steps.first { Double($0) * pointsPerSecond >= 74 } ?? 14_400
        }

        /// The mark under a point: its flag is easy to grab, its line less
        /// so, and the ruler never grabs one.
        func mark(at point: CGPoint, in list: [DiscChapter]) -> Int? {
            guard point.y >= flagTop - 2, point.y <= laneBottom else { return nil }
            let reach: CGFloat = point.y < laneTop ? 7 : 3
            return list.indices
                .map { ($0, abs(x(list[$0].time) - point.x)) }
                .filter { $0.1 <= reach }
                .min { $0.1 < $1.1 }?.0
        }
    }

    @ObservedObject var model: ChaptersModel
    let list: [DiscChapter]
    let isEditable: Bool

    static let height: CGFloat = 80
    /// A mark is held by its time. The press that grabs one can end typing
    /// a time, which puts the chapters in a new order.
    private enum Grip { case playhead, mark(Double) }
    @State private var grip: Grip?
    @State private var hover: CGPoint?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            strip
            VStack(spacing: 2) {
                zoomButton("plus.magnifyingglass", "Zoom In", "Show less of the film, in more detail (=)",
                           by: 2, disabled: model.timeline.zoom >= model.timeline.maxZoom)
                zoomButton("minus.magnifyingglass", "Zoom Out", "Show more of the film (−)",
                           by: 0.5, disabled: model.timeline.zoom <= 1)
            }
        }
        .frame(height: Self.height)
    }

    private func zoomButton(_ symbol: String, _ title: String, _ help: String, by factor: Double, disabled: Bool) -> some View {
        Button {
            model.timeline.zoom(to: model.timeline.zoom * factor, around: model.player.clock.time)
        } label: {
            Image(systemName: symbol).frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .help(help)
        .accessibilityLabel(title)
    }

    private var strip: some View {
        let scale = model.timeline
        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size, scale) }
                    .accessibilityHidden(true)
                ForEach(list.indices, id: \.self) { i in
                    if scale.x(list[i].time) > -5, scale.x(list[i].time) < geo.size.width + 5 { reachable(i, scale) }
                }
                Playhead(clock: model.player.clock, scale: scale, height: laneBottom, timecode: model.timecode) {
                    model.player.step($0 * model.timecode.nominal)
                }
                if let hover, grip == nil { label(at: hover, scale, width: geo.size.width) }
                if case .mark(let time)? = grip, let i = held(time), list.indices.contains(i) {
                    tag(caption(i), x: scale.x(list[i].time), width: geo.size.width)
                }
                if scale.zoom > 1 { scroller(scale, width: geo.size.width) }
            }
            .contentShape(Rectangle())
            .gesture(drag)
            .onContinuousHover { phase in
                guard case .active(let point) = phase else {
                    hover = nil
                    return
                }
                hover = point
                if let i = scale.mark(at: point, in: list), i > 0, isEditable { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .background(WheelListener { event, x in
                if event.type == .magnify {
                    model.timeline.zoom(to: scale.zoom * (1 + event.magnification), around: scale.time(x))
                } else {
                    let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
                    model.timeline.scroll(to: scale.start - delta * (event.hasPreciseScrollingDeltas ? 1 : 12) / scale.pointsPerSecond)
                }
            })
            .onAppear { model.timeline.width = geo.size.width }
            .onChange(of: geo.size.width) { model.timeline.width = $0 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Film timeline")
    }

    // MARK: Drawing

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ scale: Scale) {
        let timecode = model.timecode
        // Ruler. Labels are timecode, so chapters on 00:05:00:00 sit on their line.
        let step = scale.rulerStep
        var s = max(0, Int(scale.start) / step * step - step)
        while true {
            let time = timecode.seconds(ofFrame: timecode.frame(.init(hours: s / 3600, minutes: s / 60 % 60, seconds: s % 60)))
            let x = scale.x(time)
            guard time < scale.duration, x < size.width else { break }
            context.fill(Path(CGRect(x: x, y: 13, width: 1, height: 5)), with: .color(.secondary.opacity(0.5)))
            let text = Text(verbatim: scale.duration >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                                              : String(format: "%d:%02d", s / 60, s % 60))
                .font(.system(size: 10).monospacedDigit()).foregroundColor(.secondary)
            if x + 44 < size.width { context.draw(text, at: CGPoint(x: x + 4, y: 8), anchor: .leading) }
            s += step
        }

        let lane = CGRect(x: scale.x(0), y: laneTop, width: scale.x(scale.duration) - scale.x(0), height: laneBottom - laneTop)
        context.fill(Path(roundedRect: lane, cornerRadius: 4), with: .color(.primary.opacity(0.05)))
        for i in list.indices {
            let from = scale.x(list[i].time), to = scale.x(i + 1 < list.count ? list[i + 1].time : scale.duration)
            guard to > 0, from < size.width else { continue }
            let isCurrent = i == model.current
            let block = CGRect(x: from + 1, y: laneTop, width: max(1, to - from - 1), height: laneBottom - laneTop)
            context.fill(Path(roundedRect: block, cornerRadius: 3),
                         with: .color(isCurrent ? LacquerStyle.accent.opacity(scheme == .dark ? 0.42 : 0.20) : .primary.opacity(0.08)))
            // The number, then as much of the name as fits.
            if block.width > 16 {
                let visible = max(block.minX, 0)
                let number = Text(verbatim: "\(i + 1)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                let words = Text(verbatim: list[i].name.isEmpty || block.width < 60 ? "" : "  \(list[i].name)").font(.system(size: 11))
                context.draw(number + words, in: CGRect(x: visible + 6, y: block.midY - 7, width: block.maxX - visible - 9, height: 14))
            }
        }
        for i in list.indices {
            let x = scale.x(list[i].time)
            guard x > -8, x < size.width + 8 else { continue }
            let color: Color = i == model.current ? LacquerStyle.accent : Color(nsColor: .secondaryLabelColor)
            var flag = Path()
            flag.move(to: CGPoint(x: x - 4.5, y: flagTop))
            flag.addLine(to: CGPoint(x: x + 4.5, y: flagTop))
            flag.addLine(to: CGPoint(x: x + 4.5, y: flagTop + 5))
            flag.addLine(to: CGPoint(x: x, y: flagTop + 10))
            flag.addLine(to: CGPoint(x: x - 4.5, y: flagTop + 5))
            flag.closeSubpath()
            context.fill(flag, with: .color(color))
            context.fill(Path(CGRect(x: x - 0.75, y: flagTop + 8, width: 1.5, height: laneBottom - flagTop - 8)), with: .color(color))
        }
    }

    private struct Playhead: View {
        @ObservedObject var clock: FilmClock
        let scale: Scale
        let height: CGFloat
        let timecode: FilmTimecode
        let moveSeconds: (Int) -> Void

        var body: some View {
            Rectangle()
                .fill(Color.primary)
                .frame(width: 1.5, height: height - 12)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.primary).frame(width: 7, height: 6)
                }
                .offset(x: scale.x(clock.time) - 0.75, y: 12)
                .opacity(scale.shows(clock.time) ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Playhead")
                .accessibilityValue(timecode.string(at: clock.time))
                .accessibilityAdjustableAction { moveSeconds($0 == .increment ? 10 : -10) }
        }
    }

    private func scroller(_ scale: Scale, width: CGFloat) -> some View {
        let thumb = max(24, width / scale.zoom)
        let travel = max(0.001, scale.duration - scale.span)
        return Capsule()
            .fill(Color.primary.opacity(0.28))
            .frame(width: thumb, height: 5)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .offset(x: scale.start / travel * (width - thumb), y: Self.height - 11)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                let from = scrollFrom ?? scale.start
                scrollFrom = from
                model.timeline.scroll(to: from + value.translation.width / max(1, width - thumb) * travel)
            }.onEnded { _ in scrollFrom = nil })
            .accessibilityHidden(true)
    }
    @State private var scrollFrom: Double?

    // MARK: Pointer

    /// Where the mark that was grabbed is in the list now.
    private func held(_ time: Double) -> Int? { model.dragged?.index ?? model.list.firstIndex { $0.time == time } }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let grip = grip ?? model.timeline.mark(at: value.startLocation, in: list).map { Grip.mark(list[$0].time) } ?? .playhead
                self.grip = grip
                switch grip {
                case .playhead: model.player.scrub(to: model.timeline.time(value.location.x))
                case .mark(let time) where time > 0 && isEditable && abs(value.translation.width) >= 2:
                    if let i = held(time) { model.drag(i, to: model.timeline.time(value.location.x)) }
                case .mark: break
                }
            }
            .onEnded { value in
                switch grip {
                case .mark(let time)?:
                    if model.dragged != nil { model.endDrag() } else if let i = held(time) { model.go(to: i) }
                default: model.player.seek(to: model.timeline.time(value.location.x))
                }
                grip = nil
            }
    }

    private func caption(_ i: Int) -> String {
        let name = list[i].name.isEmpty ? "Scene \(i + 1)" : list[i].name
        return "\(model.timecode.string(at: list[i].time))  \(name)"
    }

    @ViewBuilder
    private func label(at point: CGPoint, _ scale: Scale, width: CGFloat) -> some View {
        if point.y < laneBottom {
            if let i = scale.mark(at: point, in: list) {
                tag(caption(i), x: scale.x(list[i].time), width: width)
            } else {
                tag(model.timecode.string(at: scale.time(point.x)), x: point.x, width: width)
            }
        }
    }

    private func tag(_ text: String, x: CGFloat, width: CGFloat) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            .fixedSize()
            // Centred on the point, held inside the strip.
            .alignmentGuide(.leading) { d in -min(max(0, x - d.width / 2), max(0, width - d.width)) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: VoiceOver

    private func reachable(_ i: Int, _ scale: Scale) -> some View {
        Color.clear
            .frame(width: 10, height: laneBottom - flagTop)
            .offset(x: scale.x(list[i].time) - 5, y: flagTop)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Chapter \(i + 1)\(list[i].name.isEmpty ? "" : ", \(list[i].name)")")
            .accessibilityValue(model.timecode.string(at: list[i].time))
            .accessibilityAddTraits(i == model.current ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(i > 0 && isEditable ? "Adjust to move it a frame at a time" : "")
            .accessibilityAction { model.go(to: i) }
            .accessibilityAdjustableAction { model.nudge($0 == .increment ? 1 : -1, i) }
            .accessibilityAction(named: "Move One Second Later") { model.nudge(model.timecode.nominal, i) }
            .accessibilityAction(named: "Move One Second Earlier") { model.nudge(-model.timecode.nominal, i) }
            .accessibilityAction(named: "Delete Chapter") { model.delete(i) }
    }
}

/// Scrolling and pinching over the timeline, which SwiftUI has no gesture for.
private struct WheelListener: NSViewRepresentable {
    /// The event and how far across the view it happened.
    var onEvent: (NSEvent, CGFloat) -> Void

    final class Listener: NSView {
        var onEvent: (NSEvent, CGFloat) -> Void = { _, _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
            }
        }

        private func take(_ event: NSEvent) -> Bool {
            let point = convert(event.locationInWindow, from: nil)
            guard event.window === window, bounds.contains(point) else { return false }
            onEvent(event, point.x)
            return true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.onEvent = onEvent }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}
