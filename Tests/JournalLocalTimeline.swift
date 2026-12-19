import Foundation

@main @MainActor
struct JournalLocalTimelineTest {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = "2025-04-15"
        let date = DiaryBrowser.date(day)!
        func record(_ text: String, _ kind: CaptureKind, hour: Int, origin: CaptureOrigin? = nil) -> Capture {
            let time = DiaryBrowser.calendar.date(byAdding: .hour, value: hour, to: date)!
            return Capture(id: UUID(), text: text, kind: kind, link: nil, createdAt: time, dueDate: nil,
                           completed: false, updatedAt: time, origin: origin)
        }
        var task = record("交付文档", .task, hour: -12)
        task.completed = true
        task.taskCompletedAt = date.addingTimeInterval(12 * 3600)
        var missing = record("没有完成时间", .task, hour: 7)
        missing.completed = true
        missing.dueDate = date
        var archived = task
        archived.archivedTaskStatus = .abandoned
        let note = record("散步\n不复制正文", .thought, hour: 8, origin: .watchVoice)
        let other = record("散步", .thought, hour: 9)
        let saved = record("https://example.org/path?key=private", .article, hour: 0)
        var records = [task, missing, archived, note, note, other, saved,
                       record("次日", .thought, hour: 24), record("历史", .thought, hour: 10, origin: .flomo)]
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            let store = JournalDocumentStore(directory: dir)
            do {
                try await store.importLocalTimeline(day: day)
                preconditionFailure("unavailable storage must not become an empty diary")
            } catch is IdeaSortFailure {}
            store.localRecords = { records }
            store.localSection = { $0.category == .task ? .work : nil }
            try await store.importLocalTimeline(day: day)
            let first = store.days[day]!
            precondition(first.items.map(\.timeLabel) == ["00:00", "08:00", "09:00", "12:00"])
            precondition(first.items[1].text == "用手表记录「散步」" && first.items.last?.text.contains("交付文档") == true)
            precondition(first.items.last?.section == .work && first.items[1].section == .life)
            let sourceID = first.items[1].evidence[0].source.rawValue
            precondition(sourceID == "随手记" && DiaryBrowser.sourceLabel(sourceID) == "NowDot")
            precondition(DiaryBrowser.sourceLabel("微信") == "微信")
            precondition(DiaryBrowser.matches(["NowDot"], day: day, sentence: first.items[1].text,
                                              time: nil, section: "生活", sources: [sourceID]))
            let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
            precondition(!json.contains("不复制正文") && !json.contains("private"))
            store.edit(day) { page in
                page.items[1].text = "用户改过"
                page.items.removeLast()
            }
            records[3].text = "改了标题"
            records.append(record("迟到", .thought, hour: 16))
            let loaded = JournalDocumentStore(directory: dir)
            loaded.localRecords = { records }
            try await loaded.importLocalTimeline(day: day)
            try await loaded.importLocalTimeline(day: day)
            let updated = loaded.days[day]!
            precondition(updated.items.count == 3 && updated.items[1].text == "用户改过")
            precondition(updated.pending.count == 1 && updated.pending[0].text.contains("迟到"))
        }
        print("通过：无模型本地日记、同名条目、手表转写、真实完成时间、重跑不覆盖与手改保护。")
    }
}
