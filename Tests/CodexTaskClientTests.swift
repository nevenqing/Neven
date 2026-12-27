import AppKit

private typealias Object = [String: Any]

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ ok: Bool, _ message: String, line: Int = #line) throws {
    if !ok { throw Failure("Line \(line): \(message)") }
}

private func expect<T>(_ error: CodexTransferError, _ run: () throws -> T, line: Int = #line) throws {
    do { _ = try run() }
    catch let actual as CodexTransferError where actual == error { return }
    throw Failure("Line \(line): expected \(error)")
}

private struct Fixture {
    let root: URL
    let client: CodexTaskClient
    let destination: CodexDestination
    let thread = "0193b111-2222-7333-8444-555555555555"

    init(_ directory: URL, shared: Bool = false) throws {
        root = directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        if shared {
            // A regular file exercises the client's transport selection. No daemon is started.
            let folder = root.appendingPathComponent("app-server-control")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appendingPathComponent("app-server-control.sock"))
        }
        client = CodexTaskClient(executable: directory.appendingPathComponent("offline-cli"), environment: [
            "PATH": "/usr/bin:/bin", "HOME": root.path, "CODEX_HOME": root.path, "NEVEN_TEST_DIR": root.path
        ])
        destination = CodexDestination(threadID: thread, title: "任务测试", directory: root.path,
                                       projectID: "0193a111-2222-7333-8444-555555555555")
    }

    func mode(_ value: String) throws {
        try value.write(to: root.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }

    func log(_ name: String) throws -> [Object] {
        let file = root.appendingPathComponent(name + ".jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Data(contentsOf: file).split(separator: 10).map { line in
            guard let entry = try JSONSerialization.jsonObject(with: Data(line)) as? Object else {
                throw Failure("Invalid fixture log entry")
            }
            return entry
        }
    }

    func requests(_ method: String) throws -> [Object] {
        try log("requests").filter { $0["method"] as? String == method }.compactMap { $0["params"] as? Object }
    }
}

/// Exercises task handoff without a CLI, model or signed-in account.
private struct OfflineExecutor: WorkspaceTaskExecutor {
    let destination: CodexDestination

    func choices(search: String) -> [CodexDestination] { [destination] }

    func submit(_ original: CodexTaskReceipt, prompt: String) throws -> CodexTaskReceipt {
        fatalError("draft must never submit")
    }
    func check(_ receipts: [UUID: CodexTaskReceipt]) -> [UUID: CodexTaskReceipt] {
        fatalError("draft must never poll")
    }
}

@main
private enum CodexTaskClientTests {
    static let prompt = "-检查 C++ 和 Swift，🌿\nhttps://example.org/a?x=1&y=a+b#片段\n第二段 100% &path=/wrong"

    static func main() async {
        do {
            let folder = URL(fileURLWithPath: CommandLine.arguments[1])
            if CommandLine.arguments.contains("--print") {
                let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                guard input.contains("离线任务"), input.contains("记录.txt"), input.contains("示例附件.md"),
                      !CommandLine.arguments.contains("--dangerously-skip-permissions") else { exit(3) }
                guard CommandLine.arguments.contains("--allowedTools"), let idx = CommandLine.arguments.firstIndex(of: "--add-dir"),
                      input.contains(CommandLine.arguments[idx+1] + "/") else { exit(4) }
                print(#"[{"type":"message"},{"type":"result","result":"已处理两个附件"}]"#)
                return
            }
            let rows = ["阅读", "花市采购", "设计", "开发", "日程"].map {
                CodexDestination(threadID: UUID().uuidString, title: $0, directory: "最近使用", projectID: BuddyDesktop.marker)
            }
            let panel = BuddyDesktop.ranked(rows, topic: nil, category: "花市", title: "买薄荷")
            try check(panel.count == 4 && panel.first?.threadID == rows[1].threadID &&
                      Set(panel.compactMap(\.threadID)).count == 4, "rank WorkBuddy chats without duplicates")
            try links(folder)
            try await isolation(Fixture(folder))
            #if !NEVEN_STANDALONE
            try validation(Fixture(folder))
            try lifecycle(Fixture(folder), shared: false)
            try lifecycle(Fixture(folder, shared: true), shared: true)
            try recovery(Fixture(folder), mode: "lost")
            try recovery(Fixture(folder), mode: "badack")
            try batch(Fixture(folder, shared: true))
            #endif
        } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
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

    @MainActor
    static func isolation(_ f: Fixture) async throws {
        let suite = "Neven.TaskExecutionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CaptureStore(fileURL: f.root.appendingPathComponent("captures.json"))
        let topics = InboxClassificationStore(directory: f.root)
        let files = ["记录.txt", "示例附件.md"].map { f.root.appendingPathComponent($0) }
        for file in files { try Data("sample".utf8).write(to: file) }
        let task = store.add("离线任务", kindOverride: .task, attachment: .files(files))!
        try taskClipboard(task)
        let topic = topics.addTopic("测试", to: "task.topics", in: .task, assigning: task)!
        let routesKey = "tasks.codex.destinations.v1"
        let receiptsKey = "tasks.codex.receipts.v1"
        let routes = try JSONEncoder().encode([topic: f.destination])
        defaults.set(routes, forKey: routesKey)
        var opens = 0
        func handoff(_ executor: CodexTaskExecutor?) -> CodexTaskHandoff {
            CodexTaskHandoff(defaults: defaults, client: executor) { _ in opens += 1; return true }
        }

        let adapter = OfflineExecutor(destination: f.destination)
        let enabled = handoff(adapter)
        #if NEVEN_STANDALONE
        enabled.setEnabled(true)
        try check(CodexTaskClient.configured(enabled: true) == nil && !enabled.isEnabled,
                  "a standalone build must refuse inherited settings and injection")
        try check(enabled.preview(task, classifications: topics) == nil, "no task lookup or drag target")
        let original = CodexTaskReceipt(destination: f.destination)
        try expect(.unavailable) { try f.client.choices(search: "") }
        try expect(.unavailable) { try f.client.submit(original, prompt: prompt) }
        try expect(.unavailable) { try f.client.check([task.id: original]) }
        try check(f.log("requests").isEmpty, "standalone transport must not start the CLI")
        print("PASS standalone build refuses personal execution, direct lookups, submission and polling")
        return
        #else
        guard let target = try enabled.client?.choices(search: "").first,
              let action = enabled.preview(task, classifications: topics),
              enabled.drop(action, into: target, store: store, classifications: topics)
        else { throw Failure("Enabled execution should allow a drop") }
        try check(enabled.draft?.files == files.map(\.path) && opens == 0, "drop is draft only")
        enabled.draft?.text += " 补充要求"
        let note = store.add("笔记原文", kindOverride: .thought)!
        let link = URL(string: "https://example.org/draft")!
        let bookmark = store.add("收藏说明", link: link, kindOverride: .article)!
        let fromMenu = handoff(adapter)
        for record in [note, bookmark] {
            fromMenu.send(record, classifications: topics)
            guard let request = fromMenu.request, request.record.id == record.id, request.prior == nil else {
                throw Failure("material handoff must allow picking a draft without applying task bindings")
            }
            fromMenu.confirm(request, store: store, classifications: topics, destination: target, files: [], remember: false)
        }
        try check(fromMenu.draft?.ids == Set([note.id, bookmark.id]) && opens == 0,
                  "menu handoff stages note and bookmark without opening an app or submitting")
        for record in [note, bookmark, task] {
            let next = enabled.preview(record, classifications: topics)!
            try check(enabled.drop(next, into: target, store: store, classifications: topics), "mixed drag")
        }
        guard let mixed = enabled.draft else { throw Failure("draft missing") }
        try check(mixed.ids.count == 3 && mixed.prompt.contains("补充要求") && mixed.prompt.contains("笔记原文")
            && mixed.prompt.contains(link.absoluteString) && mixed.files.count == 2, "append keeps edits")
        let other = CodexDestination(threadID: UUID().uuidString, title: "其他对话", directory: target.directory)
        try check(enabled.drop(action, into: other, store: store, classifications: topics), "another thread")
        try check(enabled.draft?.ids.count == 1 && enabled.otherDrafts.first?.id == mixed.id, "separate drafts")
        enabled.discardDraft()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        enabled.finishDraft(board: board)
        try check(opens == 1 && board.string(forType: .string) == mixed.prompt && enabled.minimized, "copy and open only")
        try check(defaults.data(forKey: receiptsKey) == nil && !mixed.prompt.contains("report_result"), "no execution state")
        enabled.setEnabled(false)
        try check(enabled.draft == nil && enabled.client == nil, "disconnect clears drafts")
        print("PASS mixed drafts, isolated clipboard, no execution or polling")
        #endif
    }

    static func links(_ folder: URL) throws {
        let project = folder.appendingPathComponent("项目 C++ & 100% #1")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let draft = CodexDestination(threadID: nil, title: "", directory: project.path)
        let url = try draft.draftURL(prompt)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        try check(url.scheme == "codex" && url.host == "new" && !url.absoluteString.contains("+"), "draft link encoding")
        try check(query == [URLQueryItem(name: "prompt", value: prompt), URLQueryItem(name: "path", value: project.path)],
                  "URL round trip, including a nested link and multiline C++ text")
        let plain = CodexDestination(threadID: nil, title: "", directory: "")
        let plainURL = try plain.draftURL(prompt)
        try check(URLComponents(url: plainURL, resolvingAgainstBaseURL: false)?.queryItems?.count == 1, "optional path")
        try expect(.tooLarge) { try draft.draftURL(String(repeating: "字", count: 20_000)) }
        for path in ["relative", project.path + "/absent", folder.appendingPathComponent("offline-cli").path] {
            try expect(.invalidDestination) { try CodexDestination(threadID: nil, title: "", directory: path).draftURL(prompt) }
        }
        print("PASS Chinese draft URL, project selection and path validation")
    }

    static func validation(_ f: Fixture) throws {
        let receipt = CodexTaskReceipt(destination: f.destination)
        let link = "codex://threads/" + f.thread
        try check(f.destination.threadURL?.absoluteString == link, "thread link")
        try expect(.invalidDestination) { try f.destination.draftURL(prompt) }
        for term in ["", "  \(link)  ", f.thread.uppercased()] {
            let matches = try f.client.choices(search: term)
            try check(matches.contains(f.destination), "resolve \(term) in \(f.destination.directory), got \(matches)")
        }
        try check(f.client.choices(search: UUID().uuidString).isEmpty, "unknown ID must not pick another thread")
        for request in try f.requests("thread/list") {
            try check(request["currentAccountOnly"] as? Bool == true && request["archived"] as? Bool == false,
                      "scope thread list to current account")
        }
        let wrongProject = CodexTaskReceipt(destination: CodexDestination(
            threadID: f.thread, title: "任务测试", directory: f.root.path, projectID: "other"))
        try expect(.invalidDestination) { try f.client.submit(wrongProject, prompt: prompt) }
        for text in ["", "a\0b", String(repeating: "字", count: 40_000)] {
            try expect(.tooLarge) { try f.client.submit(receipt, prompt: text) }
        }
        for state in ["archived", "moved"] {
            try f.mode(state)
            try expect(.invalidDestination) { try f.client.submit(receipt, prompt: prompt) }
        }
        try check(f.requests("thread/queue/add").isEmpty, "invalid targets must never be queued")
        try f.mode("reject")
        try expect(.rejected) { try f.client.submit(receipt, prompt: prompt) }
        try check(f.log("deliveries").isEmpty && f.requests("thread/queue/add").count == 1, "no retry on rejection")
        var missing = f.client
        missing.executable = f.root.appendingPathComponent("missing")
        try expect(.unavailable) { try missing.choices(search: "") }
        print("PASS thread identity, changed workspace, archive, rejection and missing client")
    }

    static func lifecycle(_ f: Fixture, shared: Bool) throws {
        let key = UUID()
        let original = CodexTaskReceipt(destination: f.destination)
        let accepted = try f.client.submit(original, prompt: prompt)
        guard let submission = accepted.submissionID, let sent = try f.log("deliveries").first,
              let client = sent["clientUserMessageId"] as? String, let input = sent["input"] as? [Object]
        else { throw Failure("Incomplete delivery") }
        try check(accepted.phase == .queued && UUID(uuidString: submission) != nil, "queue receipt")
        try check(sent["threadId"] as? String == f.thread && input.count == 1 && input[0]["text"] as? String == prompt,
                  "submit exact text to selected thread")
        try check(shared ? client != original.clientID : client == original.clientID, "client ID ownership")
        try check(accepted.clientID == client, "resolve client ID on receipt before leaving the app")
        let persisted = try JSONDecoder().decode(CodexTaskReceipt.self, from: JSONEncoder().encode(accepted))
        guard let queued = try f.client.check([key: persisted])[key] else { throw Failure("Missing queue receipt") }
        try check(queued.phase == .queued && queued.clientID == client && queued.submissionID == submission,
                  "reconcile queue IDs across launches")
        try f.mode("unrelated")
        var stale = queued
        stale.created = Date(timeIntervalSinceNow: -90)
        let other = try f.client.check([key: stale])[key]
        try check(other?.phase == .uncertain && other?.turnID == nil, "identical text from another user message")
        try f.mode("desktop")
        guard let live = try f.client.check([key: queued])[key] else { throw Failure("Missing desktop turn") }
        try check(live.phase == .working && live.phase.pending && live.turnID == "turn-" + submission,
                  "standalone reader reported interrupted before the desktop wrote a finish time")
        for mode in ["superseded", "stale"] {
            try f.mode(mode)
            try check(f.client.check([key: live])[key]?.phase == .uncertain, "unconfirmed old turn: " + mode)
        }
        try f.mode("completed")
        try check(f.client.check([key: live])[key]?.phase == .review, "desktop completion after provisional status")
        try f.mode("running")
        guard let working = try f.client.check([key: queued])[key] else { throw Failure("Lost task while running") }
        try check(working.phase == .working && working.turnID == "turn-" + submission, "turn association")
        try f.mode("completed")
        try check(f.client.check([key: working])[key]?.phase == .review, "completed turn waits for user review")
        try f.mode("failed")
        try check(f.client.check([key: working])[key]?.phase == .failed, "failed turn")
        try f.mode("interrupted")
        guard let stopped = try f.client.check([key: working])[key] else { throw Failure("Missing stopped turn") }
        let saved = try JSONDecoder().decode(CodexTaskReceipt.self, from: JSONEncoder().encode(stopped))
        try check(saved.restored.phase == .interrupted && !saved.restored.phase.pending && saved.interruptedAt == 2,
                  "confirmed interruption stays terminal across launches")
        try f.mode("moved")
        try check(f.client.check([key: working])[key]?.phase == .uncertain, "project changed during execution")
        try check(f.requests("thread/queue/add").count == 1 && f.log("deliveries").count == 1, "no resubmission on poll")
        print("PASS \(shared ? "shared CLI" : "stdio") delivery, ID matching, progress, review and failure")
    }

    static func recovery(_ f: Fixture, mode: String) throws {
        try f.mode(mode)
        let key = UUID()
        var receipt = CodexTaskReceipt(destination: f.destination)
        try expect(.uncertain) { try f.client.submit(receipt, prompt: prompt) }
        receipt.phase = .uncertain
        let recovered = try f.client.check([key: receipt])[key]
        try check(recovered?.phase == .queued && recovered?.submissionID != nil, "recover after dropped response")
        try check(f.requests("thread/queue/add").count == 1, "lost response must not duplicate delivery")
        print("PASS \(mode) receipt, reconciliation without a retry")
    }

    static func batch(_ f: Fixture) throws {
        var sent: [UUID: CodexTaskReceipt] = [:]
        for _ in 0..<2 {
            sent[UUID()] = try f.client.submit(CodexTaskReceipt(destination: f.destination), prompt: prompt)
        }
        let lookups = try f.requests("thread/queue/list").count
        let queued = try f.client.check(sent)
        try check(Set(queued.values.map(\.clientID)).count == 2, "shared thread must keep both client IDs")
        try f.mode("running")
        let results = try f.client.check(queued)
        for (key, receipt) in sent {
            guard let id = receipt.submissionID else { throw Failure("Missing submission ID") }
            try check(results[key]?.turnID == "turn-" + id, "same-text tasks matched wrong turn")
        }
        let turns = try f.requests("thread/turns/list")
        try check(turns.count == 1 && turns[0]["itemsView"] as? String == "summary", "batch turn lookup")
        try check(f.requests("thread/queue/list").count == lookups + 2, "one queue lookup per thread per poll")
        print("PASS same-text tasks in one thread, grouped polling and reversed turn order")
    }
}
