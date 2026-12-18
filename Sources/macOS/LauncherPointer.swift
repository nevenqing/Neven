import SwiftUI

/// A tracking area, not an enlarged button. Only the active window's launcher needs mouse motion.
struct LauncherPointer: NSViewRepresentable {
    static let radius: CGFloat = 120
    static let diameter = 2 * radius
    let update: (CGSize) -> Void

    static func offset(fromCenter delta: CGPoint) -> CGSize {
        let distance = hypot(delta.x, delta.y)
        guard distance > 2, distance < radius else { return .zero }
        // Fade in on approach, then follow proportionally near the center to avoid flipping sides.
        let t = min(1, (radius - distance) / 68)
        let strength = t * t * (3 - 2 * t) * min(1, (distance - 2) / 28)
        return CGSize(width: 1.2 * strength * delta.x / distance,
                      height: 1.0 * strength * delta.y / distance)
    }

    func makeNSView(context: Context) -> Sensor {
        let view = Sensor()
        // The unclipped hosting view's visibleRect can extend across the entire window.
        let rect = CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)
        view.addTrackingArea(NSTrackingArea(rect: rect,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: Sensor, context: Context) {
        view.update = update
    }

    final class Sensor: NSView {
        var update: ((CGSize) -> Void)?
        private var last = CGSize.zero

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(resigned(_:)),
                                   name: NSWindow.didResignKeyNotification, object: window)
            }
        }

        @objc private func resigned(_ note: Notification) { reset() }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { reset() }

        override func mouseMoved(with event: NSEvent) {
            let location = convert(event.locationInWindow, from: nil)
            let delta = CGPoint(x: location.x - bounds.midX, y: location.y - bounds.midY)
            let offset = LauncherPointer.offset(fromCenter: delta)
            if offset == .zero { reset(); return }
            guard hypot(offset.width - last.width, offset.height - last.height) > 0.02 else { return }
            last = offset
            update?(offset)
        }

        private func reset() {
            guard last != .zero else { return }
            last = .zero
            update?(.zero)
        }
    }
}
