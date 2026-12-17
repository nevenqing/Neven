import Foundation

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

@main
private enum CodexTaskClientTests {
    static let prompt = "-检查 C++ 和 Swift，🌿\nhttps://example.org/a?x=1&y=a+b#片段\n第二段 100% &path=/wrong"

    static func main() {
        do {
            let folder = URL(fileURLWithPath: CommandLine.arguments[1])
            try links(folder)
            try validation(Fixture(folder))
            try lifecycle(Fixture(folder), shared: false)
            try lifecycle(Fixture(folder, shared: true), shared: true)
            try recovery(Fixture(folder), mode: "lost")
            try recovery(Fixture(folder), mode: "badack")
            try batch(Fixture(folder, shared: true))
        } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(1)
        }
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
