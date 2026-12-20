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
    struct Gate: Sendable {
        let alreadySent: Bool
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)

        func waitForSubmission() async -> Bool {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: entered.wait(timeout: .now() + 3) == .success)
                }
            }
        }
    }

    let destination: CodexDestination
    let files: [URL]
    var gate: Gate?

    func choices(search: String) -> [CodexDestination] { [destination] }

    func submit(_ original: CodexTaskReceipt, prompt: String) throws -> CodexTaskReceipt {
        guard original.destination == destination,
              files.allSatisfy({ prompt.contains($0.path) }) else { throw CodexTransferError.rejected }
        if let gate {
            gate.entered.signal()
            guard gate.resume.wait(timeout: .now() + 5) == .success else { throw CodexTransferError.uncertain }
            if !gate.alreadySent { try Task.checkCancellation() }
        }
        var queued = original
        queued.phase = .queued
        queued.needsOpen = gate != nil
        queued.submissionID = "offline"
        return queued
    }

    func check(_ receipts: [UUID: CodexTaskReceipt]) -> [UUID: CodexTaskReceipt] {
        receipts.mapValues {
            var updated = $0
            updated.phase = .working
            return updated
        }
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
        try check(TaskClipboard.text(for: task) == nil, "only active tasks can be copied for AI")
        print("PASS local plain-text task copy, deadlines and transient clipboard")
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

        let adapter = OfflineExecutor(destination: f.destination, files: files)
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
        try check(enabled.draft?.files == files.map(\.path) && enabled.receipts.isEmpty && opens == 0, "drop is draft only")
        enabled.draft?.text += " 补充要求"
        let note = store.add("笔记原文", kindOverride: .thought)!
        let link = URL(string: "https://example.org/draft")!
        let bookmark = store.add("收藏说明", link: link, kindOverride: .article)!
        for record in [note, bookmark, task] {
            let next = enabled.preview(record, classifications: topics)!
            try check(enabled.drop(next, into: target, store: store, classifications: topics), "mixed drag")
        }
        guard let mixed = enabled.draft else { throw Failure("draft missing") }
        try check(mixed.ids.count == 3 && mixed.prompt.contains("补充要求") && mixed.prompt.contains("笔记原文")
            && mixed.prompt.contains(link.absoluteString) && mixed.files.count == 2 && enabled.receipts.isEmpty, "append keeps edits")
        let other = CodexDestination(threadID: UUID().uuidString, title: "其他对话", directory: target.directory)
        try check(enabled.drop(action, into: other, store: store, classifications: topics), "another thread")
        try check(enabled.draft?.ids.count == 1 && enabled.otherDrafts.first?.id == mixed.id, "separate drafts")
        enabled.discardDraft()
        enabled.finishDraft()
        for _ in 0..<100 where enabled.receipts[task.id]?.phase == .sending {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let receipt = enabled.receipts[task.id], receipt.phase == .queued,
              receipt.submissionID == "offline", let saved = defaults.data(forKey: receiptsKey)
        else { throw Failure("Executor never received the task and all its attachments") }

        let disabled = handoff(CodexTaskClient.configured(enabled: false))
        try check(!disabled.isEnabled && disabled.receipts.isEmpty, "no cached task polling while disconnected")
        try check(disabled.preview(task, classifications: topics) == nil, "disabled handoff should hide the drag target")
        try check(!disabled.drop(action, into: target, store: store, classifications: topics), "reject stale drop")
        disabled.send(task, classifications: topics, configure: true)
        disabled.reveal(receipt)
        disabled.forget(action)
        await disabled.refresh()
        try check(opens == 0 && disabled.request == nil && disabled.errorMessage == nil, "disabled task side effects")
        try check(defaults.data(forKey: routesKey) == routes && defaults.data(forKey: receiptsKey) == saved,
                  "disabled execution must preserve personal history")

        let restored = handoff(adapter)
        try check(restored.preview(task, classifications: topics)?.prior == target, "recover prior topic binding")
        try check(restored.receipts[task.id] == receipt, "recover queue receipt after re-enabling")
        await restored.refresh()
        try check(restored.receipts[task.id]?.phase == .working, "poll restored receipt through the injected executor")
        restored.send(task, classifications: topics)
        try check(opens == 1 && restored.receipts[task.id]?.phase == .working, "open existing delivery, never resubmit")
        print("PASS independent task executor, all attachments, disabled isolation and receipt recovery")

        for sent in [false, true] {
            let gate = OfflineExecutor.Gate(alreadySent: sent)
            let live = handoff(OfflineExecutor(destination: target, files: files, gate: gate))
            let item = store.add("切换连接", kindOverride: .task, attachment: .files(files))!
            let drop = live.preview(item, classifications: topics)!
            try check(live.drop(drop, into: target, store: store, classifications: topics), "start drop")
            live.finishDraft()
            try check(await gate.waitForSubmission(), "executor must reach gate before switching off")
            live.setEnabled(false)
            gate.resume.signal()
            for _ in 0..<100 {
                let data = defaults.data(forKey: receiptsKey)!
                let stored = try JSONDecoder().decode([UUID: CodexTaskReceipt].self, from: data)
                if stored[item.id]?.phase != .sending { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try check(live.receipts.isEmpty && live.errorMessage == nil && opens == 1, "late response must stay silent")
            live.setEnabled(true)
            try check(live.receipts[item.id]?.phase == (sent ? .queued : nil), "keep delivered receipt only")
            try check(!live.drop(drop, into: target, store: store, classifications: topics), "reject pre-disconnect drag")
            try check(handoff(adapter).receipts[item.id] == live.receipts[item.id], "restore exact receipt after restart")
            if sent {
                live.send(item, classifications: topics)
                try check(opens == 2, "reconnected task opens existing thread instead of resending")
            }
        }
        print("PASS disconnect during validation or after delivery, preserve delayed acknowledgement without reopening")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let tool = AIInstallations.Command(tool: Bundle.main.executableURL!)
        let installations = AIInstallations(workBuddy: f.root, buddyCommand: tool, doubao: f.root)
        let originalHistory = defaults.data(forKey: receiptsKey)
        for mode in [AITaskTarget.doubaoWork, .workBuddyApp, .workBuddy] {
            defaults.set(mode.rawValue, forKey: AITaskTarget.key)
            restored.select(mode)
            try check(restored.client == nil && restored.receipts.isEmpty, "hide all Codex destinations")
            try check(!restored.drop(action, into: target, store: store, classifications: topics), "reject cross-service drop")
            let fresh = restored.preview(task, classifications: topics)!
            try check(fresh.prior == nil && fresh.existing == nil, "isolated history")
            try check(!restored.drop(fresh, into: target, store: store, classifications: topics), "no thread in non-Codex route")
            try check(restored.drop(fresh, store: store, classifications: topics), "new drop preview")
            try check(restored.request == nil && restored.draft != nil && restored.runs.isEmpty, "no automatic execution")
            restored.send(task, classifications: topics)
            let stale = restored.request!
            let before = opens
            restored.select(nil)
            restored.confirmExternal(stale, store: store, folder: nil, installations: installations, board: board)
            try check(opens == before && restored.runs.isEmpty, "reject expired popup")
            restored.select(mode)
            restored.send(task, classifications: topics)
            restored.confirmExternal(restored.request!, store: store, folder: f.root, installations: installations,
                                     board: board, client: WorkBuddyClient(command: { tool }))
            if mode.opensDraft {
                try check(opens == before + 1 && files.allSatisfy { board.string(forType: .string)?.contains($0.path) == true },
                          "copy attachment paths and launch exactly once")
                try check(restored.runs.isEmpty, "draft does not create execution receipt")
            } else {
                for _ in 0..<100 where restored.runs[task.id]?.result == nil { try await Task.sleep(for: .milliseconds(25)) }
                try check(restored.runs[task.id]?.result == "已处理两个附件", "CLI result")
            }
        }
        defaults.removeObject(forKey: AITaskTarget.key)
        restored.select(.codex)
        try check(restored.preview(task, classifications: topics)?.prior == target, "restore Codex binding")
        try check(defaults.data(forKey: receiptsKey) == originalHistory, "preserve Codex receipts")
        print("PASS WorkBuddy execution, desktop drafts, attachments, stale routes, Codex restoration")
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
