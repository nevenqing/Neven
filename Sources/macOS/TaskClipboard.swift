import AppKit

/// A local, text-only handoff. Never resolve attachments or consult an AI connection.
enum TaskClipboard {
    static func text(for record: Capture) -> String? {
        guard record.category == .task, !record.completed, record.archivedTaskStatus == nil else { return nil }
        var lines = [record.taskDisplayTitle]
        if let due = record.workspaceDeadline {
            lines.append("截止 " + Capture.exactDeadlineLabel(for: due.date) + due.precision.suffix(for: due.date))
            if let rule = record.taskRecurrence { lines.append("重复 " + rule.label) }
        }
        if let body = record.taskMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            lines.append("\n" + body)
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    @MainActor
    static func write(_ record: Capture, to board: NSPasteboard) -> Bool {
        guard let text = text(for: record) else { return false }
        return writeText(text, to: board)
    }

    @MainActor
    static func writeText(_ text: String, to board: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        // ClipboardStore skips transient entries even when clipboard history is enabled.
        guard item.setString(text, forType: .string),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }
}
