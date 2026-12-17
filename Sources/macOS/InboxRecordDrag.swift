import AppKit
import SwiftUI

struct InboxRecordDropArea: Equatable {
    let category: CaptureCategory
    let frame: CGRect
}

struct InboxRecordDropAreas: PreferenceKey {
    static let defaultValue: [String: InboxRecordDropArea] = [:]

    static func reduce(value: inout [String: InboxRecordDropArea], nextValue: () -> [String: InboxRecordDropArea]) {
        value.merge(nextValue()) { _, measured in measured }
    }

    static func target(at point: CGPoint, category: CaptureCategory, in areas: [String: InboxRecordDropArea]) -> String? {
        var match: String?
        for (id, area) in areas where area.category == category && area.frame.contains(point) {
            guard match == nil else { return nil }
            match = id
        }
        return match
    }
}

struct InboxRecordInsertion: Equatable {
    let id: UUID
    let before: Bool
}

struct InboxRecordReorderArea: Equatable {
    let group: Int
    let frame: CGRect
    let visibleFrame: CGRect
}

struct InboxRecordReorderAreas: PreferenceKey {
    static let defaultValue: [UUID: InboxRecordReorderArea] = [:]

    static func reduce(value: inout [UUID: InboxRecordReorderArea], nextValue: () -> [UUID: InboxRecordReorderArea]) {
        value.merge(nextValue()) { _, measured in measured }
    }

    static func insertion(at point: CGPoint, excluding source: UUID, group: Int,
                          in areas: [UUID: InboxRecordReorderArea]) -> InboxRecordInsertion? {
        guard let (id, area) = areas.first(where: {
            $0.key != source && $0.value.group == group && $0.value.visibleFrame.contains(point)
        }) else { return nil }
        return InboxRecordInsertion(id: id, before: point.y < area.frame.midY)
    }
}

struct InboxRecordDragSurface: NSViewRepresentable {
    let origin: CGPoint
    let activate: (NSEvent.ModifierFlags) -> Void
    let drag: (CGPoint, CGPoint, Bool) -> Void
    let finish: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.origin = origin
        view.activate = activate
        view.drag = drag
        view.finish = finish
    }

    final class Surface: NSView {
        var origin = CGPoint.zero
        var activate: ((NSEvent.ModifierFlags) -> Void)?
        var drag: ((CGPoint, CGPoint, Bool) -> Void)?
        var finish: ((CGPoint?) -> Void)?
        private var start: CGPoint?
        private var dragging = false
        private var keyMonitor: Any?

        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.control) else { return }
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = event.locationInWindow
            guard dragging || hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
            let first = !dragging
            if first {
                dragging = true
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.dragging, event.window === self.window, event.keyCode == 53 else { return event }
                    self.cancelDrag()
                    return nil
                }
                NotificationCenter.default.addObserver(self, selector: #selector(lostFocus(_:)),
                    name: NSWindow.didResignKeyNotification, object: window)
            }
            drag?(position(start), position(point), first)
        }

        override func mouseUp(with event: NSEvent) {
            let didDrag = dragging
            let click = start != nil && bounds.contains(convert(event.locationInWindow, from: nil))
            resetDrag()
            if didDrag { finish?(position(event.locationInWindow)) }
            else if click { activate?(event.modifierFlags) }
        }

        @objc private func lostFocus(_ note: Notification) { cancelDrag() }

        private func cancelDrag() {
            let didDrag = dragging
            resetDrag()
            if didDrag { finish?(nil) }
        }

        override func cancelOperation(_ sender: Any?) { cancelDrag() }

        private func resetDrag() {
            start = nil
            dragging = false
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window == nil else { return }
            if dragging, let finish { DispatchQueue.main.async { finish(nil) } }
            resetDrag()
        }

        private func position(_ point: CGPoint) -> CGPoint {
            let local = convert(point, from: nil)
            return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
        }
    }
}
