import AppKit
import SwiftUI

/// Shared by the record lists, task calendar and the selected journal day.
struct InlineAddStrip: View {
    let label: String
    var hasDraft = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SuishouTheme.workspaceUpcoming)
                Text(label).font(.system(size: 13.5)).lineLimit(1)
                Spacer(minLength: 0)
                if hasDraft {
                    Text("草稿").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SuishouTheme.workspaceUpcoming).fixedSize()
                }
            }
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            .padding(.horizontal, 12).frame(height: 37)
            .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle(cornerRadius: 8))
        .accessibilityLabel(hasDraft ? "继续编辑草稿，" + label : label)
        .help((hasDraft ? "继续编辑草稿" : label) + "（⌘N）")
    }
}

extension View {
    func onInlineClickOutside(_ action: @escaping () -> Void) -> some View {
        background(InlineClickBoundary(action: action))
    }
}

private struct InlineClickBoundary: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Boundary { Boundary() }
    func updateNSView(_ view: Boundary, context: Context) { view.action = action }
    static func dismantleNSView(_ view: Boundary, coordinator: ()) { view.stop() }

    final class Boundary: NSView {
        var action: (() -> Void)?
        private var monitor: Any?
        private var beganOutside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stop()
            super.viewWillMove(toWindow: newWindow)
            guard newWindow != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window else { return }
                    let outside = !self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                    if event.type == .leftMouseDown {
                        self.beganOutside = outside
                        return
                    }
                    // Finish the click before moving the list under the pointer.
                    guard outside, self.beganOutside || event.type == .rightMouseDown else { return }
                    DispatchQueue.main.async { [weak self] in self?.action?() }
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Observe draft changes here so typing and attachment imports don't rebuild the workspace.
struct InlineRecordPrompt: View {
    @ObservedObject var controller: QuickCaptureController
    let label: String
    let category: CaptureCategory
    let date: Date?
    let topic: String?
    let action: () -> Void

    var body: some View {
        InlineAddStrip(label: label, hasDraft: controller.hasDraft(category: category, date: date, topicID: topic),
                       action: action)
            .accessibilityIdentifier("inlineAdd-" + category.rawValue)
    }
}
