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

    /// Shared with draft creation. Attachments are handled separately by the draft only.
    static func draftLines(for record: Capture) -> [String] {
        var lines: [String]
        switch record.category {
        case .idea, .memo: lines = [record.unifiedNoteText]
        case .collection:
            lines = [record.text]
            for part in [record.collectionNote, record.noteMarkdown].compactMap({ $0 }) where !part.isEmpty && !lines.contains(part) {
                lines.append(part)
            }
        case .task: lines = [text(for: record) ?? record.taskDisplayTitle]
        }
        if let link = record.link?.absoluteString, !lines.contains(where: { $0.contains(link) }) { lines.append(link) }
        return lines
    }

    @MainActor
    static func write(_ record: Capture, to board: NSPasteboard) -> Bool {
        if record.category == .task {
            guard let text = text(for: record) else { return false }
            return writeText(text, to: board)
        }
        var material = record
        if material.link?.isFileURL == true { material.link = nil }
        let content = draftLines(for: material).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return false }
        return writeText(content, to: board)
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
