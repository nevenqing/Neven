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

        let files = find(automatic).attachment!
        for origin: CaptureOrigin in [.macQuick, .phoneInput, .macClipboard] {
            let text = origin == .macClipboard ? files.title : ""
            let task = store.add(text, kindOverride: .task, attachment: files, origin: origin)!
            precondition(task.dueDate == nil && task.taskDisplayTitle == files.title && FilingDate(task) == nil)
        }
        let dropped = store.add("", kindOverride: .task, attachment: files, fallbackDueDate: day)!
        precondition(dropped.dueDate == day && dropped.taskDisplayTitle == files.title)
        let typed = store.add(note, capturedAt: created, kindOverride: .task, attachment: files)!
        precondition(typed.dueDate == CaptureClassifier.dueDate(in: note, capturedAt: created))
        precondition(typed.taskDisplayTitle == "核对截图")
        let bookmarkOnly = store.add(files.title, kindOverride: .article, attachment: files)!
        precondition(store.setCategory(.task, for: bookmarkOnly.id))
        precondition(find(bookmarkOnly.id).dueDate == nil && find(bookmarkOnly.id).taskDisplayTitle == files.title)
        print("PASS filenames never set task dates, including file-only entry, calendar fallback and conversion")

        let phoneTitle = "截图 · 2026年12月25日 10:11"
        let macTitle = "截图 " + clock.formatted(date: .numeric, time: .standard)
        guard case .files(let urls) = files else { fatalError("Expected shared file") }
        let multiple = CaptureAttachment.files(urls + [root.appendingPathComponent("说明.pdf")])
        let examples: [(String, CaptureAttachment, CaptureOrigin?)] = [
            (phoneTitle, files, .phoneScreenshot), ("截图 · 2026-12-17 21:12", files, .phoneScreenshot),
            (macTitle, .image(png), nil), (filename, multiple, .macClipboard)
        ]
        for (title, media, origin) in examples {
            let direct = store.add(title, kindOverride: .task, attachment: media, origin: origin)!
            precondition(direct.dueDate == nil && direct.taskDisplayTitle == title)
            // With no explicit heading a multi-file capture displays all filenames.
            let heading = media.count > 1 ? (title, "") : nil
            let item = store.add(title, kindOverride: .article, attachment: media, formattedBody: heading, origin: origin)!
            // Via the sidebar and the editor, including a round trip through a note.
            precondition(store.setCategory(.idea, for: item.id))
            precondition(store.setCategory(.task, for: item.id))
            let converted = find(item.id)
            precondition(converted.dueDate == nil && converted.taskDisplayTitle == title)
            precondition(converted.attachment == media && FilingDate(converted) == nil)
            var draft = store.add(title, kindOverride: .article, attachment: media, formattedBody: heading, origin: origin)!
            draft.changeCategory(to: .task)
            draft.dueDate = CaptureClassifier.dueDate(in: draft.text, capturedAt: draft.createdAt)
            precondition(store.update(draft, preserveDueDate: false))
            let result = find(draft.id)
            precondition(result.dueDate == nil && result.taskDisplayTitle == title && result.attachment == media)
            precondition(store.rescheduleTask(result.id, to: clock, precision: .time))
            precondition(find(result.id).dueDate == clock && find(result.id).taskDisplayTitle == title)
        }
        let unnamed = store.add(filename, kindOverride: .article, attachment: multiple)!
        precondition(store.setCategory(.task, for: unnamed.id))
        precondition(find(unnamed.id).dueDate == nil && find(unnamed.id).taskDisplayTitle == multiple.title)
        var legacy = store.add(phoneTitle, kindOverride: .task, attachment: files, origin: .phoneScreenshot)!
        legacy.dueDateIsManual = nil
        precondition(FilingDate(legacy) == nil)
        legacy.taskMarkdown = note
        precondition(FilingDate(legacy)?.date == CaptureClassifier.dueDate(in: note, capturedAt: legacy.createdAt))
        legacy.dueDate = CaptureClassifier.dueDate(in: phoneTitle, capturedAt: legacy.createdAt)
        precondition(legacy.dueDate != nil && legacy.taskDisplayTitle == phoneTitle)
        let renamed = store.add("截图 · 明天核对报价", capturedAt: created, kindOverride: .article,
                                attachment: files, origin: .phoneScreenshot)!
        precondition(store.setCategory(.task, for: renamed.id))
        precondition(find(renamed.id).dueDate == calendar.date(byAdding: .day, value: 1, to: created))
        let textOnly = store.add(phoneTitle, kindOverride: .task)!
        precondition(textOnly.dueDate != nil)
        print("PASS screenshot titles and multi-file conversions keep attachments, user dates and edited titles")
    }

    @MainActor static func checkShareIntents(in root: URL) async throws {
        let queue = root.appendingPathComponent("Inbox")
        let file = root.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        let receiver = PhoneShareReceiver()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let day = calendar.date(byAdding: .day, value: 2, to: start)!
        let url = URL(string: "https://example.org/article")!
        let source = "今天更新的分析报告"
        let instruction = "后天下午三点发送给团队\n确认收件人"
        let article = SharedCapture(date: start, fragments: [source], urls: [url], note: instruction, destination: .task)
        let untimed = SharedCapture(date: start, fragments: [source], urls: [url], note: "核对报价", destination: .task)
        let plain = SharedCapture(date: start, urls: [url], note: "明天核对报价", destination: .task)
        let cleared = SharedCapture(date: start, urls: [url], note: "明天核对报价", destination: .task, taskDate: .init(date: nil))
        let notes = ["# 周末出行\n\n- [ ] 订票", "| 产品 | 规格 |\n| --- | --- |\n| a | b |",
                     "- [ ] 买丝带\n- [ ] 准备包装盒", "# [资料](https://example.org/article)\n\n正文"]
            .map { SharedCapture(fragments: [$0], destination: .idea) }
        let oldTitle = "会议通知 2024-03-11"
        let pageOnly = SharedCapture(date: start, fragments: [oldTitle], urls: [url], destination: .task)
        var scheduled = SharedCapture(date: start, fragments: [source], urls: [url], destination: .task)
        scheduled.taskDate = .init(date: day)
        let sentence = SharedCapture(date: start, fragments: ["后天核对 https://example.org/article"], destination: .task)
        let shares = [article, untimed, plain, cleared, pageOnly, scheduled, sentence] + notes
        for share in shares { try share.publish(in: queue) }
        try await receiver.drain(in: queue, store: store)
        let reopened = CaptureStore(fileURL: file)
        precondition(receiver.issue == nil && reopened.records.count == shares.count)
        func saved(_ share: SharedCapture) -> Capture { reopened.records.first { $0.id == share.id }! }
        let task = saved(article)
        precondition(task.taskDisplayTitle == "发送给团队" && task.link == url)
        precondition(task.dueDate == calendar.date(bySettingHour: 15, minute: 0, second: 0, of: day))
        precondition(task.taskMarkdown == "确认收件人\n\n\(source)\n\n\(url.absoluteString)")
        precondition(saved(untimed).dueDate == nil && saved(untimed).taskDisplayTitle == "核对报价")
        precondition(saved(plain).taskDisplayTitle == "核对报价" && saved(plain).taskMarkdown == url.absoluteString)
        precondition(saved(cleared).dueDate == nil && saved(cleared).dueDateIsManual == true)
        precondition(pageOnly.taskDateOverride == .init(date: nil))
        precondition(saved(pageOnly).dueDate == nil && saved(pageOnly).taskDisplayTitle == oldTitle)
        precondition(saved(scheduled).dueDate == day && saved(scheduled).taskDisplayTitle == source)
        precondition(saved(sentence).dueDate == day && saved(sentence).taskDisplayTitle.hasPrefix("核对"))
        for sample in notes {
            precondition(saved(sample).category == .idea && saved(sample).unifiedNoteText == sample.text)
        }
        precondition(CaptureMarkdown.listPreview(in: "## 走哪条路\n\n沿河走到桥头", excluding: "路线") == "沿河走到桥头")
        precondition(CaptureMarkdown.listPreview(in: "## 走哪条路", excluding: "路线") == "走哪条路")
        precondition(CaptureMarkdown.listPreview(in: notes[1].text, excluding: "产品 · 规格") == "a · b")
        precondition(CaptureMarkdown.listPreview(in: notes[2].text, excluding: "买丝带") == "准备包装盒")
        let escaped = "# 计划\n\n| 甲 | 乙 |\n|:--|--:|\n| A\\|B | **第二项** |"
        precondition(CaptureMarkdown.listPreview(in: escaped, excluding: "计划") == "A|B · 第二项")
        precondition(CaptureMarkdown.listPreview(in: "A | B\n普通文本", excluding: "测试") == "A | B")
        precondition(CaptureMarkdown.listPreview(in: "[路线](https://example.org/map) 和 **集合点**", excluding: "计划") == "路线 和 集合点")
        precondition(CaptureMarkdown.listPreview(in: "| 数量 |\n|---|\n| |", excluding: "数量") == nil)
        precondition(CaptureMarkdown.listPreview(in: String(repeating: "a", count: 10000), excluding: "标题")?.count == 512)
        let page = URL(string: "https://example.org/article")!
        var bookmarkRow = Capture(id: UUID(), text: "参考文章", kind: .article, link: page, createdAt: .now,
                                  dueDate: nil, completed: false, updatedAt: .now)
        bookmarkRow.noteMarkdown = "## 参考文章\n\(page.absoluteString)\nexample.org\n**周五给团队看第三页**"
        precondition(bookmarkRow.listSummary(title: "参考文章") == "周五给团队看第三页")
        bookmarkRow.noteMarkdown = page.absoluteString
        precondition(bookmarkRow.listSummary(title: "参考文章") == "example.org")
        bookmarkRow.noteMarkdown = nil
        bookmarkRow.collectionNote = "带上采购清单"
        precondition(bookmarkRow.listSummary(title: "参考文章") == "带上采购清单")
        precondition(bookmarkRow.savedMessage(topic: "参考") == "已存入收藏 · 参考")
        let generated = UUID().uuidString + ".png"
        bookmarkRow.link = nil
        bookmarkRow.collectionNote = nil
        bookmarkRow.attachment = .files([URL(fileURLWithPath: generated)])
        precondition(bookmarkRow.listHeading(generated) == "图片")
        precondition(bookmarkRow.listSummary(title: "看图") == nil)
        precondition(bookmarkRow.listHeading("项目编号 \(generated)") == "项目编号 \(generated)")
        precondition(bookmarkRow.attachment?.title == generated)
        bookmarkRow.attachment = .files([URL(fileURLWithPath: "产品规划.pdf")])
        precondition(bookmarkRow.listSummary(title: "阅读") == "产品规划.pdf")
        print("PASS bounded list previews for tables, escaped pipes, links, blank rows and checklists")
        print("PASS shared actions outrank web metadata, preserve source, user date overrides and verbatim Markdown notes")
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("capture-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try await checkSharedTaskDates(in: temp.appendingPathComponent("share-dates"))
        try await checkShareIntents(in: temp.appendingPathComponent("share-intents"))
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
        precondition(passage.draftText == "第一段\n第二段\n\n来自 网页\nhttps://example.org/read/1")
        precondition(SelectedPassage(link.absoluteString, application: nil, url: link)?.draftText == link.absoluteString)
        print("PASS selection text, link and application, empty/private source")
        var previews = [SelectedPassage]()
        let service = SelectionCapture { previews.append($0); return true }
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        var problem: NSString?
        precondition(service.responds(to: NSSelectorFromString("captureSelection:userData:error:")))
        paste.setString("内容片段", forType: .string)
        paste.setString(link.absoluteString, forType: .URL)
        service.captureSelection(paste, userData: nil, error: &problem)
        precondition(problem == nil && previews.count == 1 && previews.first?.link == link)
        precondition(previews.first?.text == "内容片段" && store.records.isEmpty && changes == 0)
        SelectionCapture { _ in false }.captureSelection(paste, userData: nil, error: &problem)
        precondition(problem != nil && store.records.isEmpty)
        problem = nil
        paste.clearContents()
        service.captureSelection(paste, userData: nil, error: &problem)
        precondition(problem != nil && previews.count == 1 && store.records.isEmpty && changes == 0)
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
        precondition(receiver.issue == nil && store.records.count == 5)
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
        precondition(store.records.count == 4 && !store.records.contains(where: { $0.id == memo.id }))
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
        precondition(changes >= 5)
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
