import AppKit
import Foundation

@main
struct CaptureEntryFlow {
    @MainActor static func checkSharedTaskDates(in root: URL) async throws {
        let queue = root.appendingPathComponent("Inbox")
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let receiver = PhoneShareReceiver()
        let calendar = Calendar.current
        let created = calendar.startOfDay(for: Date())
        let day = calendar.date(byAdding: .day, value: 6, to: created)!
        let clock = calendar.date(bySettingHour: 15, minute: 25, second: 0, of: day)!
        let filename = "截屏 2024-03-11 09.30.00.png"
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

        func screenshot(_ date: SharedCapture.TaskDate?, note: String = "", backToCollection: Bool = false) throws -> UUID {
            var entry = SharedCapture()
            entry.date = created
            entry.filenames = [filename]
            precondition(entry.category == .collection)
            entry.note = note
            entry.destination = .task
            entry.taskDate = date
            if backToCollection {
                entry.destination = .collection
                precondition(entry.taskDateOverride == nil)
            }
            let slot = entry.staging(in: queue).appendingPathComponent("0")
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            try png.write(to: slot.appendingPathComponent(filename))
            try entry.publish(in: queue)
            return entry.id
        }

        let note = "明天上午九点核对截图"
        let automatic = try screenshot(nil)
        let allDay = try screenshot(.init(date: clock), note: note)
        let timed = try screenshot(.init(date: clock, hasTime: true), note: note)
        let cleared = try screenshot(.init(date: nil), note: note)
        let bookmark = try screenshot(.init(date: clock, hasTime: true), note: note, backToCollection: true)

        // A share already in the queue when the app is upgraded has no taskDate field.
        let oldID = UUID()
        let oldFolder = queue.appendingPathComponent(oldID.uuidString)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let old: [String: Any] = ["id": oldID.uuidString, "date": created.timeIntervalSinceReferenceDate,
                                  "fragments": ["任务 明天提交"], "urls": [], "filenames": [], "note": ""]
        try JSONSerialization.data(withJSONObject: old).write(to: oldFolder.appendingPathComponent("share.json"))
        try await receiver.drain(in: queue, store: store)
        precondition(receiver.issue == nil && store.records.count == 6)
        func find(_ id: UUID) -> Capture { store.records.first { $0.id == id }! }
        for id in [automatic, allDay, timed, cleared, bookmark] {
            let record = find(id)
            precondition(record.origin == .phoneShare && record.createdAt == created)
            precondition(record.category == (id == bookmark ? .collection : .task))
            guard case let .files(files) = record.attachment, files.count == 1 else { fatalError("Screenshot lost") }
            let data = try Data(contentsOf: files[0])
            precondition(data == png)
        }
        precondition(find(automatic).dueDate == nil)
        precondition(find(allDay).dueDate == day && find(allDay).deadlinePrecision == .allDay)
        precondition(find(timed).dueDate == clock && find(timed).deadlinePrecision == .time)
        precondition(find(cleared).dueDate == nil && find(cleared).dueDateIsManual == true)
        precondition(find(bookmark).dueDate == nil && find(bookmark).manualPrecision == nil)
        precondition(find(oldID).category == .task && find(oldID).dueDate == calendar.date(byAdding: .day, value: 1, to: created))
        print("PASS screenshot dates, manual overrides, clear, collection switch, original bytes and pre-upgrade share")
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("capture-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try await checkSharedTaskDates(in: temp.appendingPathComponent("share-dates"))
        let queue = temp.appendingPathComponent("Inbox")
        try fm.createDirectory(at: queue, withIntermediateDirectories: true)
        let file = temp.appendingPathComponent("private/captures.json")
        do {
        let check = CaptureStore(fileURL: temp.appendingPathComponent("entry/captures.json"))
        let raw = "明天下午三点 和客户讨论产品方案"
        var task = check.add(raw, kindOverride: .task)!
        precondition(task.taskDisplayTitle == "和客户讨论产品方案" && task.originalTaskInput == raw)
        precondition(Calendar.current.component(.hour, from: task.dueDate!) == 15)
        task.applyWorkspaceSchedule(nil, recurrence: nil)
        precondition(task.originalTaskInput == raw && task.dueDate == nil)
        for (sample, frequency) in [("每月15号交房租", TaskRecurrence.Frequency.monthly), ("每周五交房租", .weekly), ("每天交房租", .daily)] {
            let entry = check.add(sample, kindOverride: .task)!
            precondition(entry.taskRecurrence?.frequency == frequency && entry.taskDisplayTitle == "交房租")
        }
        let literal = check.add(raw, kindOverride: .task, inferDueDate: false)!
        precondition(literal.taskDisplayTitle == raw && literal.dueDate == nil)
        for kind in [CaptureKind.article, .thought] {
            let entry = check.add(raw, kindOverride: kind)!
            precondition(entry.text == raw && entry.dueDate == nil && entry.originalTaskInput == nil)
        }
        let inline = URL(string: "https://example.org/body")!
        let supplied = URL(string: "https://example.org/source")!
        let withLink = raw + "\n" + inline.absoluteString
        let note = check.add(withLink, link: file, kindOverride: .thought)!
        precondition(note.link == inline && note.dueDate == nil && note.kind == .thought)
        let article = check.add(withLink, link: supplied, attachment: .files([file]))!
        precondition(article.link == supplied && article.kind == .article && article.dueDate == nil)
        let smart = check.add(raw)!
        precondition(smart.kind == .task && smart.originalTaskInput == raw && smart.taskDisplayTitle == task.taskDisplayTitle)
        let selected = Calendar.current.date(byAdding: .day, value: 6, to: Date())!
        let timed = check.add("任务 09:30 去开会", fallbackDueDate: selected)!
        precondition(timed.kind == .task && Calendar.current.isDate(timed.dueDate!, inSameDayAs: selected))
        precondition(Calendar.current.component(.hour, from: timed.dueDate!) == 9)
        precondition(CaptureClassifier.detectedDeadline(in: "\u{60}明天\u{60} https://example.org/tomorrow") == nil)
        print("PASS typed dates, recurrence, source retention and literal inputs")
        }
        let store = CaptureStore(fileURL: file)
        var changes = 0
        store.onLocalSyncChange = { changes += 1 }
        let receiver = PhoneShareReceiver()
        let link = URL(string: "https://example.org/read/1")!
        precondition(SelectedPassage("  \n", application: "App", url: link) == nil)
        precondition(SelectedPassage("原文", application: "App", url: file)?.link == nil)
        precondition(SelectedPassage("原文", application: "App", url: URL(string:"https://u:p@example.org"))?.link == nil)
        let passage = SelectedPassage(" 第一段\n第二段 ", application: "网页", url: link)!
        precondition(passage.save(to: store))
        let saved = store.records[0]
        precondition(saved.origin == .macSelection && saved.category == .idea && saved.link == link && saved.quickMemoText == "第一段\n第二段\n\n来自 网页\nhttps://example.org/read/1")
        print("PASS selection, link and application, empty/private source")
        let serviceStore = CaptureStore(fileURL: temp.appendingPathComponent("service/captures.json"))
        let service = SelectionCapture(store: serviceStore)
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        var problem: NSString?
        precondition(service.responds(to: NSSelectorFromString("captureSelection:userData:error:")))
        paste.setString("内容片段", forType: .string)
        paste.setString(link.absoluteString, forType: .URL)
        service.captureSelection(paste, userData: nil, error: &problem)
        precondition(problem == nil && serviceStore.records.first?.link == link)
        precondition(serviceStore.records.first?.quickMemoText?.hasPrefix("内容片段") == true)
        paste.clearContents()
        service.captureSelection(paste, userData: nil, error: &problem)
        precondition(problem != nil && serviceStore.records.count == 1)
        print("PASS macOS service selector, private pasteboard with source, empty selection")
        var webpage = SharedCapture()
        webpage.append("示例网页")
        webpage.append(link)
        webpage.append(link)
        webpage.note = "补充说明"
        try webpage.publish(in: queue)
        var task = SharedCapture()
        task.append("任务 明天交文档")
        try task.publish(in: queue)
        var memo = SharedCapture()
        memo.append("正文")
        memo.destination = .memo
        try memo.publish(in: queue)
        var forced = SharedCapture()
        forced.append(link)
        forced.destination = .idea
        try forced.publish(in: queue)
        var media = SharedCapture()
        media.filenames = ["样本.txt","样本.txt"]
        let stage = media.staging(in: queue)
        for index in 0..<2 {
            let folder = stage.appendingPathComponent(String(index))
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("附件\(index)".utf8).write(to: folder.appendingPathComponent(media.filenames[index]))
        }
        try await receiver.drain(in: queue, store: store)
        precondition(!store.hasProcessed(media.id))
        try media.publish(in: queue)
        try await receiver.drain(in: queue, store: store)
        precondition(receiver.issue == nil && store.records.count == 6)
        func find(_ id: UUID) -> Capture { store.records.first(where: { $0.id == id })! }
        let page = find(webpage.id)
        precondition(page.origin == .phoneShare && page.link == link && page.category == .collection && page.noteMarkdown == "https://example.org/read/1\n\n补充说明")
        precondition(find(task.id).category == .task && find(task.id).dueDate != nil && !find(task.id).text.hasPrefix("任务"))
        precondition(find(memo.id).category == .idea && find(forced.id).category == .idea)
        guard case let .files(urls) = find(media.id).attachment, urls.count == 2 else { fatalError("Attachment loss") }
        for index in 0..<2 {
            let bytes = try Data(contentsOf: urls[index])
            precondition(bytes == Data("附件\(index)".utf8))
        }
        print("PASS partial staging, webpage, comment, keyword & date, explicit route, same-name attachments")
        try webpage.publish(in: queue)
        precondition(store.delete(memo.id))
        try memo.publish(in: queue)
        try await receiver.drain(in: queue, store: store)
        precondition(store.records.count == 5 && !store.records.contains(where: { $0.id == memo.id }))
        let rest = try fm.contentsOfDirectory(atPath: queue.path)
        precondition(rest.isEmpty)
        var broken = SharedCapture()
        broken.filenames = ["../outside.txt"]
        try broken.publish(in: queue)
        try await receiver.drain(in: queue, store: store)
        precondition(!store.hasProcessed(broken.id) && receiver.issue != nil && fm.fileExists(atPath: queue.appendingPathComponent(broken.id.uuidString).path))
        print("PASS duplicate delivery, no resurrection, invalid file retained")
        let item = try PhoneVoiceDraft.make(in: store.localDirectory)
        try Data("test".utf8).write(to: item.url)
        let reopened = CaptureStore(fileURL: file)
        let pending = try PhoneVoiceDraft.pending(in: reopened)
        precondition(pending.first?.id == item.id)
        do {
            _ = try item.commit("  ", to: reopened)
            fatalError("Empty transcript accepted")
        } catch { precondition(fm.fileExists(atPath: item.url.path)) }
        let text = "第一句话。\n第二句话。"
        let record = try item.commit(text, to: reopened)
        precondition(record.origin == .phoneVoice && record.quickMemoText == text && record.attachment == nil && record.category == .idea)
        precondition(!fm.fileExists(atPath: item.url.path))
        try Data("late".utf8).write(to: item.url)
        let final = CaptureStore(fileURL: file)
        let duplicates = try PhoneVoiceDraft.pending(in: final)
        precondition(duplicates.isEmpty && !fm.fileExists(atPath: item.url.path))
        precondition(final.records.first(where: {$0.id == item.id})?.quickMemoText == text)
        precondition(changes >= 6)
        print("PASS draft recovery, empty transcript protection, commit & cleanup, sync signal")
        for category in CaptureCategory.filingDestinations {
            let target = PhoneVoiceDraft.Target(category: category, topicID: "project", fallbackDay: nil, inferDate: true)
            let new = try PhoneVoiceDraft.make(in: final.localDirectory, target: target)
            try Data("audio".utf8).write(to: new.url)
            let recovered = try PhoneVoiceDraft.pending(in: final).first!
            precondition(recovered.id == new.id && recovered.target == target && recovered.date == new.date)
            let command = "明天下午三点给物业打电话"
            let saved = try recovered.commit(command, to: final)
            precondition(saved.category == category && saved.topicAssignment?.topicID == "project")
            precondition((saved.dueDate != nil) == (category == .task))
            precondition((saved.quickMemoText != nil) == (category == .idea))
            precondition(!fm.fileExists(atPath: new.url.deletingPathExtension().appendingPathExtension("json").path))
        }
        let noDate = PhoneVoiceDraft.Target(category: .task, topicID: nil, fallbackDay: nil, inferDate: false)
        let undated = try PhoneVoiceDraft.make(in: final.localDirectory, target: noDate)
        try Data("audio".utf8).write(to: undated.url)
        let explicit = try undated.commit("明天跟进", to: final)
        precondition(explicit.category == .task && explicit.dueDate == nil && explicit.dueDateIsManual == true)
        print("PASS phone voice respects type, folder and date options across interruptions")
        let badFile = temp.appendingPathComponent("broken.json")
        try Data("invalid".utf8).write(to: badFile)
        let readOnly = CaptureStore(fileURL: badFile)
        let draft = try PhoneVoiceDraft.make(in: readOnly.localDirectory)
        try Data("audio".utf8).write(to: draft.url)
        do {
            _ = try draft.commit("文字", to: readOnly)
            fatalError("Failed commit accepted")
        } catch { precondition(fm.fileExists(atPath: draft.url.path)) }
        let awaiting = SharedCapture(fragments: ["保留此条"])
        try awaiting.publish(in: queue)
        try await receiver.drain(in: queue, store: readOnly)
        precondition(fm.fileExists(atPath: queue.appendingPathComponent(awaiting.id.uuidString).path))
        print("PASS failed disk save retains both audio draft and queued share")
    }
}
