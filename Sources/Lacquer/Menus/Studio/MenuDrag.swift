import CoreGraphics

// Where a dragged group ends up. Everything is in frame pixels (1920×1080),
// so the preview's size on screen only matters for the snapping distance.

extension MenuPlacement {
    subscript(group: MenuGroup) -> CGSize {
        get {
            switch group {
            case .title: return CGSize(width: titleX, height: titleY)
            case .buttons: return CGSize(width: buttonsX, height: buttonsY)
            }
        }
        set {
            switch group {
            case .title: titleX = newValue.width; titleY = newValue.height
            case .buttons: buttonsX = newValue.width; buttonsY = newValue.height
            }
        }
    }
}

enum MenuDrag {
    /// A line shown while something is snapped to it.
    struct Guide: Hashable {
        enum Axis { case vertical, horizontal }
        var axis: Axis
        var position: CGFloat
    }

    struct Move: Equatable {
        /// The group's new offset, for `MenuPlacement`.
        var offset: CGSize
        var rect: CGRect
        var guides: [Guide]
    }

    /// Moves a group that sat at `rect` with `offset` when the drag began.
    /// It stays inside the title-safe area and, within `snap` pixels, lines
    /// up with the frame's centre, the safe edges, the other group or its
    /// own home position.
    static func move(_ rect: CGRect, offset: CGSize, by translation: CGSize,
                     other: CGRect? = nil, snap: CGFloat = 0) -> Move {
        let safe = MenuGeometry.titleSafe
        let home = rect.offsetBy(dx: -offset.width, dy: -offset.height)
        var moved = keepInside(rect.offsetBy(dx: translation.width, dy: translation.height), safe)
        var guides: [Guide] = []

        if snap > 0 {
            var x = [Target(from: moved.midX, to: MenuGeometry.frame.midX), Target(from: moved.minX, to: safe.minX),
                     Target(from: moved.maxX, to: safe.maxX), Target(from: moved.minX, to: home.minX, isHome: true)]
            var y = [Target(from: moved.midY, to: MenuGeometry.frame.midY), Target(from: moved.minY, to: safe.minY),
                     Target(from: moved.maxY, to: safe.maxY), Target(from: moved.minY, to: home.minY, isHome: true)]
            if let other {
                x += [Target(from: moved.minX, to: other.minX), Target(from: moved.midX, to: other.midX),
                      Target(from: moved.maxX, to: other.maxX)]
                y += [Target(from: moved.minY, to: other.minY), Target(from: moved.midY, to: other.midY),
                      Target(from: moved.maxY, to: other.maxY)]
            }
            if let hit = nearest(x, within: snap, allowed: { inside(moved.offsetBy(dx: $0, dy: 0), safe) }) {
                moved = moved.offsetBy(dx: hit.distance, dy: 0)
                if !hit.isHome { guides.append(Guide(axis: .vertical, position: hit.to)) }
            }
            if let hit = nearest(y, within: snap, allowed: { inside(moved.offsetBy(dx: 0, dy: $0), safe) }) {
                moved = moved.offsetBy(dx: 0, dy: hit.distance)
                if !hit.isHome { guides.append(Guide(axis: .horizontal, position: hit.to)) }
            }
        }
        return Move(offset: CGSize(width: (moved.minX - home.minX).rounded(), height: (moved.minY - home.minY).rounded()),
                    rect: moved, guides: guides)
    }

    private struct Target {
        var from: CGFloat, to: CGFloat
        /// The style's own position: snaps, but needs no line.
        var isHome = false
        var distance: CGFloat { to - from }
    }

    private static func nearest(_ targets: [Target], within limit: CGFloat, allowed: (CGFloat) -> Bool) -> Target? {
        targets.filter { abs($0.distance) <= limit && allowed($0.distance) }
            .min { abs($0.distance) < abs($1.distance) }
    }

    private static func inside(_ rect: CGRect, _ safe: CGRect) -> Bool {
        safe.insetBy(dx: -0.5, dy: -0.5).contains(rect)
    }

    /// A group larger than the area lines up with its top left.
    private static func keepInside(_ rect: CGRect, _ safe: CGRect) -> CGRect {
        CGRect(x: max(safe.minX, min(rect.minX, safe.maxX - rect.width)),
               y: max(safe.minY, min(rect.minY, safe.maxY - rect.height)),
               width: rect.width, height: rect.height)
    }
}
