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
        let matches = areas.filter { $0.value.category == category && $0.value.frame.contains(point) }
        return matches.count == 1 ? matches.first?.key : nil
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
    let drag: (CGPoint) -> Void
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
        var drag: ((CGPoint) -> Void)?
        var finish: ((CGPoint?) -> Void)?
        private var start: CGPoint?
        private var dragging = false

        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.control) else { return }
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = event.locationInWindow
            guard dragging || hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
            dragging = true
            drag?(position(for: event))
        }

        override func mouseUp(with event: NSEvent) {
            let didDrag = dragging
            let click = start != nil && bounds.contains(convert(event.locationInWindow, from: nil))
            start = nil
            dragging = false
            if didDrag { finish?(position(for: event)) }
            else if click { activate?(event.modifierFlags) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window == nil else { return }
            if dragging, let finish { DispatchQueue.main.async { finish(nil) } }
            start = nil
            dragging = false
        }

        private func position(for event: NSEvent) -> CGPoint {
            let local = convert(event.locationInWindow, from: nil)
            return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
        }
    }
}
