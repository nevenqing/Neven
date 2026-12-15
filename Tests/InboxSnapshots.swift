import SwiftUI
import WebKit

@main @MainActor
enum InboxSnapshots {
    static let temp = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("fixture")
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                try await snapshot()
                print("PASS isolated inbox appearance snapshots")
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
        app.run()
    }

    static func intake(_ clipboard: ClipboardStore, board: NSPasteboard) throws {
        clipboard.checkForChanges()
        func copy(_ plain: String) {
            board.clearContents()
            precondition(board.setString(plain, forType: .string))
            clipboard.checkForChanges()
        }
        copy("测试剪贴板")
        copy("测试剪贴板")
        precondition(clipboard.entries.count == 1)
        let clip = clipboard.entries[0]
        let group = clipboard.createCollection("测试分组")!
        clipboard.toggleCollection(group.id, for: clip.id)
        let other = clipboard.createCollection("另一组")!
        precondition(!clipboard.renameCollection(group.id, to: "  "))
        precondition(!clipboard.renameCollection(group.id, to: other.name))
        precondition(clipboard.renameCollection(group.id, to: "  营业执照  "))
        clipboard.setCollectionColor(group.id, to: .purple)
        clipboard.deleteCollection(other.id)
        let restored = ClipboardStore(storageURL: temp.appendingPathComponent("clipboard.json"), pasteboard: board,
                                      sourceApplication: { nil })
        precondition(restored.collections.first?.name == "营业执照" && restored.collections.first?.labelColor == .purple)
        precondition(restored.entries.first?.collectionIDs.contains(group.id) == true)
        let reserved = clipboard.reserveInboxCapture(for: clip.id, replacing: false)!
        precondition(clipboard.markInInbox(clip.id))
        precondition(clipboard.reserveInboxCapture(for: clip.id, replacing: false) == reserved)
        clipboard.toggleRecording()
        copy("暂停时不应采集")
        clipboard.toggleRecording()
        precondition(clipboard.entries.count == 1 && clipboard.restore(clip))
        precondition(board.string(forType: .string) == clip.text)
        clipboard.delete(clip.id)
        precondition(clipboard.entries.isEmpty && clipboard.undoLastDeletion())
        precondition(clipboard.entries[0].isInInbox && clipboard.entries[0].collectionIDs.contains(group.id))
        clipboard.deleteCollection(group.id)
        precondition(clipboard.entries[0].collectionIDs.isEmpty)
        let drop = ClipboardInboxDrop()
        let anchor = ClipboardDropButton(category: nil)
        drop.anchor = anchor
        var destinations: [CaptureCategory?] = []
        anchor.save = { id, target in
            precondition(id == clip.id)
            destinations.append(target)
        }
        for category: CaptureCategory? in [nil, .task, .idea, .collection] {
            drop.begin(clip.id)
            precondition(drop.commit(category) && !drop.commit(category))
            drop.end()
        }
        precondition(destinations == [nil, .task, .idea, .collection])
        print("PASS intelligent drop and explicit task, note and bookmark drop delivered once")
        print("PASS private clipboard capture, deduplication, pause, restore, filing, send receipt and undo")
        let folder = temp.appendingPathComponent("flomo")
        let files = folder.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("sample".utf8).write(to: files.appendingPathComponent("plan.txt"))
        let input = folder.appendingPathComponent("notes.json")
        let id = UUID()
        let item: [String: Any] = ["id": id.uuidString, "text": "旅行记录", "createdAt": "2026-01-01T10:00:00Z",
                                   "attachments": ["files/plan.txt", "files/missing.jpg"]]
        func write(_ rows: [[String: Any]]) throws {
            try JSONSerialization.data(withJSONObject: ["version": 1, "source": "flomo", "notes": rows]).write(to: input)
        }
        try write([item])
        let batch = try FlomoImport.readExport(at: input)
        precondition(batch.notes.count == 1 && batch.notes.first?.id == id)
        precondition(batch.notes.first?.files.count == 1 && batch.notes.first?.missingFiles == ["files/missing.jpg"])
        try write([item, item])
        precondition((try? FlomoImport.readExport(at: input)) == nil)
        print("PASS flomo manifest, missing files and duplicate identity checks")
    }

    static var state = ""
    // Drive the actual sidebar, bypassing neither the inspector nor its save barrier.
    static func rapidTaskSwitch(_ window: NSWindow, store: CaptureStore, session: InboxDetailSession) async throws {
        let original = store.records.first { $0.kind == .task && $0.taskMarkdown?.contains("核对布局") == true }!
        let tomorrow = store.records.first { row in
            row.kind == .task && row.dueDate.map(Calendar.current.isDateInTomorrow) == true
        }!
        let snapshot = Dictionary(uniqueKeysWithValues: store.records.map { ($0.id, $0.taskMarkdown ?? "") })
        let edit = "切换前最后输入的一行\n\n| 项目 | 状态 |\n| --- | --- |\n| 测试 | 已完成 |"
        func web(_ view: NSView) -> WKWebView? {
            if let editor = view as? WKWebView { return editor }
            for child in view.subviews {
                if let editor = web(child) { return editor }
            }
            return nil
        }
        func waitForBody(_ text: String, leaving prior: WKWebView? = nil) async throws -> WKWebView {
            let limit = ContinuousClock.now + .seconds(6)
            while ContinuousClock.now < limit {
                if session.feedback.target == nil, let root = window.contentView, let current = web(root),
                   current !== prior, !current.isLoading,
                   let value = try? await current.evaluateJavaScript("currentMarkdown()") as? String,
                   value == text { return current }
                try await Task.sleep(for: .milliseconds(15))
            }
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        func click(_ y: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: .init(x: 152, y: 620 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(9))
            }
        }
        let first = try await waitForBody(original.taskMarkdown!)
        // Deliberately leave the final keystroke in WebKit without a Swift notification.
        _ = try await first.callAsyncJavaScript("toggleSource(); rawInput.value = text;",
                                                arguments: ["text": edit], contentWorld: .page)
        for y: CGFloat in [144, 182, 106, 144, 106, 182] { try await click(y) }
        let second = try await waitForBody(tomorrow.taskMarkdown ?? "", leaving: first)
        try await click(106)
        let returned = try await waitForBody(edit, leaving: second)
        try await Task.sleep(for: .milliseconds(500))
        let file = temp.appendingPathComponent("captures.json")
        let doc = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: file))
        var expected = snapshot
        expected[original.id] = edit
        precondition(Dictionary(uniqueKeysWithValues: doc.records.map { ($0.id, $0.taskMarkdown ?? "") }) == expected)
        _ = try await returned.callAsyncJavaScript("toggleSource(); rawInput.value = text;",
                                                   arguments: ["text": original.taskMarkdown!], contentWorld: .page)
        let saved = await withCheckedContinuation { result in
            session.flushRecord(original.id) { result.resume(returning: $0) }
        }
        precondition(saved && store.records.first(where: { $0.id == original.id })?.taskMarkdown == original.taskMarkdown)
        print("PASS AppKit rapid category switches, final task edit on disk and no cross-record changes")
    }

    // Send AppKit events directly to the isolated 1050 × 620 test window. Never
    // use the system event stream or a foreground application for this check.
    static func inspect(_ window: NSWindow) async throws {
        func click(_ x: CGFloat, _ y: CGFloat, expect: String) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 620 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(kind == .leftMouseDown ? 45 : 500))
            }
            // A cold WebKit editor flushes asynchronously before a module change.
            for _ in 0..<80 where state != expect { try await Task.sleep(for: .milliseconds(50)) }
            guard state == expect else {
                print("FAIL click expected \(expect), got \(state)")
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            if let host = window.contentView, ["calendar", "search"].contains(state) {
                try writeSnapshot(host, name: "task-" + state)
            }
            print("PASS AppKit click " + state)
        }
        try await click(36, 145, expect: "idea")
        try await click(36, 190, expect: "collection")
        try await click(36, 235, expect: "journal")
        try await click(36, 100, expect: "task")
        try await click(590, 34, expect: "calendar")
        try await click(36, 288, expect: "search")
    }

    static func writeSnapshot(_ host: NSView, name: String) throws {
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        let target = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try png.write(to: target)
    }

    static func imageCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try Data(contentsOf: Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("AppMark.png"))
        let jpeg = NSBitmapImageRep(data: png)!.representation(using: .jpeg, properties: [:])!
        for (bytes, type) in [(png, NSPasteboard.PasteboardType.png), (jpeg, .init("public.jpeg"))] {
            let file = try ClipboardPreview.temporaryImageFile(bytes, type: nil)
            let view = AttachmentImageView(source: file, pasteboard: board)
            view.image = NSImage(size: NSSize(width: 8, height: 8))
            guard let menu = view.menu, menu.items.map(\.title) == ["复制图片"] else {
                fatalError("Missing image preview action")
            }
            menu.performActionForItem(at: 0)
            try FileManager.default.removeItem(at: file.deletingLastPathComponent())
            precondition(board.data(forType: type) == bytes && board.data(forType: .png) != nil)
            precondition(board.string(forType: .fileURL) == nil)
            let revision = board.changeCount
            precondition(!AttachmentPasteboard.writeImage(at: file, to: board))
            precondition(board.changeCount == revision)
        }
        // Simulate a gallery with an unavailable file and an audio attachment
        // before two image pages. The panel is never ordered on screen.
        let first = temp.appendingPathComponent("first.png")
        let second = temp.appendingPathComponent("second.jpg")
        let sound = temp.appendingPathComponent("audio.m4a")
        try png.write(to: first)
        try jpeg.write(to: second)
        try Data().write(to: sound)
        let pages = AttachmentPreview.galleryEntries([sound, first, temp.appendingPathComponent("missing.png"), second])
        precondition(pages.map(\.index) == [1, 3])
        let panel = OutsideDismissPreview.Panel(contentRect: NSRect(x: 0, y: 0, width: 840, height: 500),
                                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        func click(_ type: NSEvent.EventType, _ point: NSPoint, control: Bool = false) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? [.control] : [],
                               timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let center = NSPoint(x: 420, y: 250)
        let right = click(.rightMouseDown, center)
        precondition(panel.imageMenu(for: right) == nil)
        var revealed: URL?
        var removed: Int?
        for entry in pages {
            let actions = AttachmentImageActions(
                copyImage: { precondition(AttachmentPasteboard.writeImage(at: entry.url, to: board)) },
                copyFile: { precondition(AttachmentPasteboard.writeFile(entry.url, to: board)) },
                reveal: { revealed = entry.url }, remove: { removed = entry.index })
            panel.imagePage = AttachmentImageView(source: entry.url, actions: actions)
            guard let menu = panel.imageMenu(for: right) else { fatalError("Missing enlarged image menu") }
            precondition(menu.items.map(\.title) == actions.commands.map(\.rawValue))
            if #available(macOS 15, *) {
                precondition(menu.items.filter { !$0.isAlternate }.map(\.title) == ["复制", "在 Finder 中显示", "移除附件"])
            }
            precondition(panel.imageMenu(for: click(.leftMouseDown, center, control: true)) === menu)
            precondition(panel.imageMenu(for: click(.rightMouseDown, NSPoint(x: 2, y: 2))) === menu)
            precondition(panel.imageMenu(for: click(.leftMouseDown, center)) == nil)
            menu.performActionForItem(at: 0)
            precondition(board.data(forType: entry.index == 1 ? .png : .init("public.jpeg")) == (entry.index == 1 ? png : jpeg))
            menu.performActionForItem(at: 1)
            precondition(board.string(forType: .fileURL) != nil)
            menu.performActionForItem(at: 2)
            menu.performActionForItem(at: 3)
            precondition(revealed == entry.url && removed == entry.index)
        }
        panel.imagePage = nil
        precondition(panel.imageMenu(for: right) == nil)
        print("PASS preview menu copies original PNG/JPEG, preserves attachment indices, handles secondary clicks")
    }

    static func snapshot() async throws {
        try imageCopy()
        let store = CaptureStore(fileURL: temp.appendingPathComponent("captures.json"))
        let models = InboxClassificationStore(directory: temp)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardStore(storageURL: temp.appendingPathComponent("clipboard.json"), pasteboard: board, sourceApplication: { nil })
        try intake(clipboard, board: board)
        try await WorkspaceAIChat.verifyActions(in: temp.appendingPathComponent("assistant"), clipboard: clipboard)
        let detail = InboxDetailSession()
        let quick = QuickCaptureController(store: store, classifications: models)
        let audio = AutomaticAudioTranscription(store: store, detailSession: detail)
        let titles = ["整理工作台的图标与字号", "给窗台上的迷迭香浇水", "预约下一次复盘，检查移动端与电脑之间的同步是否及时", "确认新版本的发布计划", "订周末的车票", "阅读设计周报"]
        for (i, title) in titles.enumerated().reversed() {
            let due = Calendar.current.date(byAdding: .day, value: [-2,0,1,12,3,30][i], to: Date())!
            let body = i == 0 ? "核对布局、间距和颜色。\n\n- 任务列表\n- 详情页" : i == 3 ? "周三前完成第一轮验收。" : ""
            let saved = store.add(title, kindOverride: .task, fallbackDueDate: due, formattedBody: (title,body))!
            if i < 3 { models.addTopic(["👨🏻‍💻 工作","🌱 生活","阅读计划"][i], to: "task.topics", in: .task, assigning: saved) }
        }
        // Exercise the same reschedule mutation as a click in a list and a change in the inspector.
        var sample = store.records.first { $0.category == .task }!
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        sample.dueDate = calendar.date(byAdding: .minute, value: 935, to: start)!
        sample.dueDateIsManual = true
        sample.manualPrecision = .time
        let rule = TaskRecurrence(frequency: .monthly)
        sample.taskRecurrence = rule
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        sample.applyWorkspaceSchedule(tomorrow, recurrence: rule)
        precondition(sample.dueDate == calendar.date(byAdding: .minute, value: 935, to: tomorrow))
        precondition(sample.taskRecurrence == rule && sample.taskRecurrenceAnchor == start)
        sample.applyWorkspaceSchedule(nil, recurrence: nil)
        precondition(sample.dueDate == nil && sample.taskRecurrence == nil && sample.taskRecurrenceAnchor == nil)
        print("PASS reschedule keeps time and cadence, clear removes recurrence")
        let firstNote = store.add("随想", kindOverride: .thought, formattedBody: ("随想", "春日出行计划"))!
        let note = store.add("花市记录", kindOverride: .inbox,
                             formattedBody: ("花市记录", "浇水与日照"), quickMemoText: "花市记录\n浇水与日照\n\n- 兰花\n- 迷迭香")!
        let bookmark = store.add("周末阅读", kindOverride: .article,
                                 formattedBody: ("周末阅读", "手绘地图上的城市故事"))!
        let journal = JournalDocumentStore(directory: temp)
        func dueOffset(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: .now)! }
        let firstDay = DiaryBrowser.key(dueOffset(1))
        let phoneID = UUID()
        for _ in 0..<2 {
            precondition(journal.acceptMobileEntry(phoneID, day: firstDay, section: "生活", minute: 1160, text: "晚饭后沿着河边散步。"))
        }
        precondition(journal.days[firstDay]?.items.count == 1)
        journal.edit(firstDay) { $0.items.removeAll() }
        let reloaded = JournalDocumentStore(directory: temp)
        precondition(reloaded.acceptMobileEntry(phoneID, day: firstDay, section: "生活", minute: 1160, text: "晚饭后沿着河边散步。"))
        precondition(reloaded.days[firstDay]?.items.isEmpty == true)
        precondition(reloaded.recordRun(day: DiaryBrowser.key(dueOffset(2)), wechat: false, feishu: true, latest: dueOffset(3)))
        precondition(DiaryBrowser.grid(DiaryBrowser.date("2024-02-09")!).compactMap { $0 }.count == 29)
        precondition(DiaryBrowser.grid(DiaryBrowser.date("2026-03-10")!).count == 42)
        precondition(DiaryBrowser.date("2026-02-29") == nil)
        precondition(DiaryBrowser.matches(["会议", "飞书", "09"], day: "2026-12-13", sentence: "复盘会议",
                                          time: "09:30", section: "工作", sources: ["飞书"]))
        precondition(!DiaryBrowser.matches(["会议", "微信"], day: "2026-12-13", sentence: "复盘会议",
                                           time: "09:30", section: "工作", sources: ["飞书"]))
        let leap = calendar.date(from: .init(year: 2024, month: 1, day: 31))!
        let february = TaskCalendarPeriod.month.step(1, from: leap)
        precondition(calendar.component(.day, from: february) == 29)
        precondition(TaskCalendarPeriod.week.step(-1, from: TaskCalendarPeriod.week.step(1, from: leap)) == leap)
        print("PASS diary combined search and calendar boundaries")
        precondition(DiaryBrowser.timeRank("09:30") < DiaryBrowser.timeRank("下午"))
        precondition(DiaryBrowser.timeRank("下午") < DiaryBrowser.timeRank("19:20"))
        precondition(DiaryBrowser.timeRank(nil) > DiaryBrowser.timeRank("23:59"))
        let summary = DiaryDigest.extract(["讨论了下一版日历的交互。保留了当天的视图。", "商定下周上线。"])
        precondition(!summary.isEmpty && summary.filter { $0 == "。" }.count == 1)
        precondition(DiaryDigest.extract(["整理项目进展。","整理项目进展。"]) == "整理项目进展。")
        print("PASS diary digest, timeline order, calendar boundaries and phone contribution idempotence after deletion")
        for (n, sentence) in [(1,"和团队敲定了下周的发布计划。"), (2,"修改了阅读清单的分组方式。"),
                              (4,"整理了本周的客户访谈记录。"), (11,"讨论了手表录音的交互细节。"), (44,"确定了秋季出行路线。")] {
            reloaded.edit(DiaryBrowser.key(dueOffset(n))) { page in
                page.items = [
                    JournalItem(section: .life, text: "晚饭后沿着河边散步。", minuteOfDay: 1160),
                    JournalItem(section: .work, text: sentence, evidence: [.init(source: .feishu, title: "", text: sentence, links: [])], minuteOfDay: 570),
                    JournalItem(section: .work, text: "收到试用反馈，确认两个需要调整的细节。", evidence: [.init(source: .wechat, title: "", text: "收到试用反馈。", links: [])], timePeriod: .afternoon)
                ]
            }
        }
        let cases: [(String, Int, Bool, Capture?)] = [
            ("light",1050,false,nil),("dark",1050,true,nil),("narrow",630,false,nil),
            ("compact-detail",720,false,nil),("notes",1000,true,note),
            ("notes-narrow",490,false,firstNote),("collection",1000,false,bookmark),
            ("today",1016,true,nil),("minimum",490,false,nil),("journal",980,true,nil),("journal-light",1100,false,nil),("journal-compact",510,false,nil),("journal-calendar",980,false,nil)
        ]
        for (name,width,dark,record) in cases {
            if name.hasPrefix("journal") { UserDefaults.standard.set(name == "journal-calendar", forKey: "snapshot.diaryCalendar") }
            let frame = NSRect(x: 0, y: 0, width: width, height: name == "minimum" ? 460 : 620)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = InboxView(store: store, quickCapture: quick, classifications: models,
                                 audioTranscription: audio, detailSession: detail, clipboardStore: clipboard,
                                 openClipboardHistory: {}, weekRequest: .constant(nil),
                                 inboxRequest: .constant(record.map { InboxNavigationRequest(target: .record($0.id)) }),
                                 module: name.hasPrefix("journal") ? "journal" : (record?.category ?? .task).rawValue,
                                 selections: name == "today" ? [.task: InboxSmartFilter.taskToday.rawValue] : [:])
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(frame.size)
            window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(name == "light" ? 1800 : 580))
            try writeSnapshot(host, name: name)
            if name == "light" {
                try await rapidTaskSwitch(window, store: store, session: detail)
                try await inspect(window)
            }
            window.close()
        }
        let raw = "明天下午三点 和客户讨论产品方案"
        quick.prepareDraft(category: .task, date: nil)
        quick.draft = raw
        precondition(quick.visibleDeadline != nil && !quick.destinations.isEmpty)
        let topic = quick.destinations[0]
        quick.destinationID = topic.id
        let preview = NSHostingView(rootView: QuickCaptureView(controller: quick))
        let frame = NSRect(x: -15000, y: -15000, width: 514, height: 248)
        let popup = NSPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        popup.isReleasedWhenClosed = false
        popup.contentView = preview
        popup.setContentSize(frame.size)
        popup.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        try writeSnapshot(preview, name: "task-entry")
        let saved = quick.saveDraft()!
        precondition(saved.taskDisplayTitle == "和客户讨论产品方案" && models.topicID(for: saved) == topic.id)
        quick.prepareDraft(category: .idea, date: nil)
        quick.draft = "任务：明天整理资料\n\n- 访谈"
        precondition(quick.visibleDeadline == nil)
        try await Task.sleep(for: .milliseconds(350))
        try writeSnapshot(preview, name: "note-entry")
        let plain = quick.saveDraft()!
        precondition(plain.category == .idea && plain.dueDate == nil && plain.unifiedNoteText.hasPrefix("任务：明天"))
        quick.prepareDraft(category: .collection, date: nil)
        quick.draft = raw
        precondition(quick.visibleDeadline == nil && quick.saveDraft()?.category == .collection)
        popup.close()
        print("PASS quick capture type, task date, topic and literal Markdown note")
    }
}
