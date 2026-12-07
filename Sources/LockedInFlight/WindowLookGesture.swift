import AppKit

enum WindowSeatSide {
    case left, right

    init(seat: String) {
        switch seat.last?.uppercased() {
        case "D", "E", "F": self = .right
        default: self = .left
        }
    }

    var bearingOffset: Double { self == .left ? -90 : 90 }
    static let panLimit = 65.0
}

@MainActor
final class WindowLookGesture: NSObject {
    private let drag = NSPanGestureRecognizer()
    private let move: (Double) -> Void
    private var horizontalScroll: Bool?

    init(map: NSView, move: @escaping (Double) -> Void) {
        self.move = move
        super.init()
        drag.target = self
        drag.action = #selector(handleDrag(_:))
        drag.isEnabled = false
        map.addGestureRecognizer(drag)
    }

    var isEnabled: Bool {
        get { drag.isEnabled }
        set {
            guard newValue != drag.isEnabled else { return }
            horizontalScroll = nil
            drag.isEnabled = newValue
        }
    }

    @objc private func handleDrag(_ sender: NSPanGestureRecognizer) {
        guard sender.state == .began || sender.state == .changed || sender.state == .ended else { return }
        let delta = sender.translation(in: sender.view).x
        sender.setTranslation(.zero, in: sender.view)
        shiftPanorama(by: delta)
    }

    /// A diagonal trackpad stroke keeps its initial purpose until both fingers lift.
    /// Vertical strokes and pinches remain available to the flight's zoom controller.
    func handleHorizontalScroll(_ event: NSEvent) -> Bool {
        guard isEnabled, event.type == .scrollWheel else { return false }
        if !event.momentumPhase.isEmpty { return false }
        let phase = event.phase
        if phase.contains(.began) || phase.contains(.mayBegin) || phase.isEmpty { horizontalScroll = nil }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if horizontalScroll == nil && (dx != 0 || dy != 0) { horizontalScroll = abs(dx) > abs(dy) }
        let handled = horizontalScroll == true
        if handled && !phase.contains(.cancelled) {
            shiftPanorama(by: dx * (event.hasPreciseScrollingDeltas ? 1 : 8))
        }
        if phase.contains(.ended) || phase.contains(.cancelled) { horizontalScroll = nil }
        return handled
    }

    private func shiftPanorama(by points: CGFloat) {
        guard let map = drag.view, points.isFinite, points != 0 else { return }
        move(-Double(points / max(1, map.bounds.width)) * (2 * WindowSeatSide.panLimit))
    }
}
