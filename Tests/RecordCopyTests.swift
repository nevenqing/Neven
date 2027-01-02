import AppKit

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ ok: Bool, _ message: String, line: Int = #line) throws {
    if !ok { throw Failure("Line \(line): \(message)") }
}

@main @MainActor
private enum RecordCopyTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let files = ["记录.txt", "示例附件.md"].map { root.appendingPathComponent($0) }
        for file in files { try Data("sample".utf8).write(to: file) }
        let task = store.add("离线任务", kindOverride: .task, attachment: .files(files))!
        try taskClipboard(task)
    }

    static func taskClipboard(_ original: Capture) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var task = original
        task.originalTaskInput = "旧输入"
        try check(TaskClipboard.text(for: task) == "离线任务", "no attachment paths or hidden metadata")
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 14, minute: 5))!
        task.applyWorkspaceSchedule(date, recurrence: .init(frequency: .daily), precision: .time)
        task.taskMarkdown = "- 复核清单\n- 确认报价"
        try check(TaskClipboard.write(task, to: board), "copy a task without a connection")
        let copied = board.string(forType: .string)
        try check(copied == "离线任务\n截止 " + Capture.exactDeadlineLabel(for: date) +
                  " 14:05\n重复 每天\n\n- 复核清单\n- 确认报价", "absolute deadline and intact Markdown")
        try check(board.types?.contains(.init("org.nspasteboard.TransientType")) == true &&
                  board.string(forType: .fileURL) == nil, "do not capture task copies in clipboard history")
        task.applyWorkspaceSchedule(date, recurrence: nil, precision: .period("下午"))
        try check(TaskClipboard.text(for: task)?.contains(" 下午\n") == true, "preserve approximate time")
        task.applyWorkspaceSchedule(date, recurrence: nil, precision: .allDay)
        try check(TaskClipboard.text(for: task)?.contains("00:00") == false, "all-day tasks have no clock")
        task.completed = true
        try check(!TaskClipboard.write(task, to: board) && board.string(forType: .string) == copied,
                  "a changed task should not replace the clipboard")
        task.changeCategory(to: .idea)
        try check(TaskClipboard.text(for: task) == nil, "do not apply task formatting to notes")
        var note = original
        note.kind = .thought
        note.noteTitle = "复盘"
        note.noteMarkdown = "保留笔记正文"
        note.link = URL(fileURLWithPath: "/tmp/private-file.md")
        try check(TaskClipboard.write(note, to: board) && board.string(forType: .string) == "复盘\n保留笔记正文",
                  "note copy includes only title and text, excluding local links and attachment paths")
        var bookmark = original
        bookmark.kind = .article
        bookmark.text = "资料"
        bookmark.collectionNote = "收藏批注"
        bookmark.noteMarkdown = bookmark.collectionNote
        bookmark.link = URL(string: "https://example.org/source")
        try check(TaskClipboard.write(bookmark, to: board) &&
                  board.string(forType: .string) == "资料\n\n收藏批注\n\nhttps://example.org/source" &&
                  board.string(forType: .fileURL) == nil && board.types?.contains(.init("org.nspasteboard.TransientType")) == true,
                  "bookmark copy preserves source and annotation once, without attachments or clipboard history")
        print("PASS local plain-text task, note and bookmark copies, deadlines and transient clipboard")
    }
}
