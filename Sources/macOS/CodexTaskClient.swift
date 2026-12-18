import Foundation

struct CodexDestination: Codable, Hashable, Sendable {
    let threadID: String?
    let title: String
    let directory: String
    var projectID: String? = nil

    func matches(_ other: Self) -> Bool {
        threadID == other.threadID && directory == other.directory && projectID == other.projectID
    }

    var threadURL: URL? {
        guard let threadID, UUID(uuidString: threadID) != nil else { return nil }
        return URL(string: "codex://threads/" + threadID)
    }

    func draftURL(_ prompt: String) throws -> URL {
        guard threadID == nil else { throw CodexTransferError.invalidDestination }
        if !directory.isEmpty {
            var isDirectory: ObjCBool = false
            guard directory.hasPrefix("/"), FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw CodexTransferError.invalidDestination }
        }
        var parts = URLComponents()
        parts.scheme = "codex"
        parts.host = "new"
        var query = [URLQueryItem(name: "prompt", value: prompt)]
        if !directory.isEmpty { query.append(URLQueryItem(name: "path", value: directory)) }
        parts.queryItems = query
        // The receiver decodes form query parameters, including '+' as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, url.absoluteString.utf8.count < 60000 else { throw CodexTransferError.tooLarge }
        return url
    }
}

enum CodexTransferError: LocalizedError {
    case unavailable, invalidDestination, rejected, uncertain, missingFile, tooLarge, cannotOpen

    var errorDescription: String? {
        switch self {
        case .unavailable: "暂时连不上本机 Codex。请确认已安装并登录，也可以选择打开新对话。"
        case .invalidDestination: "原项目或对话已不可用。请在「Codex 选项」中重新选择。"
        case .rejected: "Codex 没有接收任务。请检查对话和登录状态。"
        case .uncertain: "没有收到回执。请先在 Codex 中核对，避免重复提交。"
        case .missingFile: "附件不可用，任务未发送。请确认文件已下载后重试。"
        case .tooLarge: "内容太长，未发送。请缩短备注或使用附件。"
        case .cannotOpen: "无法打开 Codex，请确认已安装桌面应用。"
        }
    }
}

struct CodexTaskReceipt: Codable, Equatable, Sendable {
    enum Phase: String, Codable {
        case sending, queued, working, review, interrupted, failed, uncertain
        var pending: Bool { self == .queued || self == .working || self == .uncertain }
    }

    let destination: CodexDestination
    var clientID = UUID().uuidString.lowercased()
    var submissionID: String?
    var turnID: String?
    // Old receipts could say "interrupted" without any evidence that the turn ended.
    var interruptedAt: TimeInterval?
    var phase: Phase = .sending
    var created = Date()
    var needsOpen = false

    static let trackingLimit: TimeInterval = 2 * 60 * 60

    var restored: Self {
        var result = self
        if phase == .sending || (phase == .interrupted && interruptedAt == nil) {
            result.phase = .uncertain
        }
        return result
    }
}

/// A short-lived local RPC session. Queries read indexed metadata only.
/// Never resume an existing desktop session on a second standalone server.
private final class CodexTaskRPC {
    typealias Object = [String: Any]
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var sequence = 0
    private let timeout: DispatchWorkItem

    init(executable: URL, arguments: [String], environment: [String: String]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        if arguments.first == "queue" { process.standardError = output }
        else { process.standardError = FileHandle.nullDevice }
        timeout = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        do { try process.run() } catch { throw CodexTransferError.unavailable }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
    }

    func close() {
        timeout.cancel()
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning { process.terminate() }
    }

    func bootstrap() throws {
        _ = try request("initialize", [
            "clientInfo": ["name": "neven", "title": "Neven", "version": "1"],
            "capabilities": ["experimentalApi": true]
        ])
        try write(["method": "initialized"])
    }

    private func write(_ object: Object) throws {
        var frame = try JSONSerialization.data(withJSONObject: object)
        frame.append(10)
        try input.fileHandleForWriting.write(contentsOf: frame)
    }

    private func line() throws -> Data {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                return line
            }
            guard buffer.count < 12 * 1024 * 1024 else { throw CodexTransferError.unavailable }
            let next = output.fileHandleForReading.availableData
            guard !next.isEmpty else { throw CodexTransferError.unavailable }
            buffer.append(next)
        }
    }

    func request(_ method: String, _ params: Object) throws -> Object {
        sequence += 1
        try write(["id": sequence, "method": method, "params": params])
        while true {
            let data = try line()
            guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
                  object["id"] as? Int == sequence, object["method"] == nil else { continue }
            guard let result = object["result"] as? Object else { throw CodexTransferError.rejected }
            return result
        }
    }

    func sharedQueueID(threadID: String) throws -> (id: String, needsOpen: Bool) {
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw CodexTransferError.uncertain }
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.count >= 6, words[0] == "Queued", words[1] == "message",
               UUID(uuidString: String(words[2])) != nil,
               words[5].trimmingCharacters(in: .punctuationCharacters).lowercased() == threadID.lowercased() {
                return (String(words[2]), output.contains("could not resume"))
            }
        }
        throw CodexTransferError.uncertain
    }
}

typealias CodexTaskExecutor = any WorkspaceTaskExecutor<CodexDestination, CodexTaskReceipt>

struct CodexTaskClient: WorkspaceTaskExecutor {
    static func configured(enabled: Bool = WorkspaceConfiguration.current.codexTasksEnabled) -> CodexTaskExecutor? {
        enabled && WorkspaceConfiguration.current.allowsPersonalConnections ? CodexTaskClient() : nil
    }

    private typealias Object = [String: Any]
    var executable: URL?
    var arguments = ["app-server", "--stdio"]
    var environment: [String: String] = [
        "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
        "TMPDIR": FileManager.default.temporaryDirectory.path
    ]

    private func connection(_ options: [String]? = nil) throws -> CodexTaskRPC {
        guard WorkspaceConfiguration.current.allowsPersonalConnections,
              let url = executable ?? (try? CodexCLI.executable()) else { throw CodexTransferError.unavailable }
        let rpc = try CodexTaskRPC(executable: url, arguments: options ?? arguments, environment: environment)
        if options == nil {
            do { try rpc.bootstrap() }
            catch { rpc.close(); throw CodexTransferError.unavailable }
        }
        return rpc
    }

    private func threads(_ rpc: CodexTaskRPC, ids: [String]? = nil, term: String = "") throws -> [CodexDestination] {
        var args: Object = ["currentAccountOnly": true, "archived": false, "useStateDbOnly": true,
                            "sortKey": "updated_at", "limit": 80]
        if let ids { args["includedThreadIds"] = ids }
        if !term.isEmpty { args["searchTerm"] = term }
        let response = try rpc.request("thread/list", args)
        return (response["data"] as? [Object] ?? []).compactMap { thread in
            guard let id = thread["id"] as? String, UUID(uuidString: id) != nil,
                  let cwd = thread["cwd"] as? String, cwd.hasPrefix("/"),
                  thread["parentThreadId"] as? String == nil, thread["ephemeral"] as? Bool != true,
                  thread["canAcceptDirectInput"] as? Bool != false else { return nil }
            let name = (thread["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CodexDestination(threadID: id, title: name.isEmpty ? "未命名对话 · " + id.suffix(6) : name,
                                    directory: cwd, projectID: thread["projectId"] as? String)
        }
    }

    func choices(search: String) throws -> [CodexDestination] {
        let rpc = try connection()
        defer { rpc.close() }
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID(uuidString: term) ?? URL(string: term).flatMap {
            $0.scheme == "codex" && $0.host == "threads" ? UUID(uuidString: $0.lastPathComponent) : nil
        }
        if let id { return try threads(rpc, ids: [id.uuidString.lowercased()]) }
        return try threads(rpc, term: term)
    }

    func submit(_ original: CodexTaskReceipt, prompt: String) throws -> CodexTaskReceipt {
        guard let threadID = original.destination.threadID, original.destination.threadURL != nil
        else { throw CodexTransferError.invalidDestination }
        guard !prompt.isEmpty, prompt.utf8.count < 100000, !prompt.contains("\0") else { throw CodexTransferError.tooLarge }
        let rpc = try connection()
        defer { rpc.close() }
        let choices = try threads(rpc, ids: [threadID])
        guard choices.contains(where: original.destination.matches) else { throw CodexTransferError.invalidDestination }
        // The connection may have been switched off while verifying this thread.
        // Once the queue operation starts we must finish reading its receipt.
        try Task.checkCancellation()
        var receipt = original
        // With a shared server, the official CLI arbitrates session ownership
        // and resumes idle threads without creating a second worker.
        let home = environment["CODEX_HOME"] ?? ((environment["HOME"] ?? NSHomeDirectory()) + "/.codex")
        if FileManager.default.fileExists(atPath: home + "/app-server-control/app-server-control.sock") {
            let cli = try connection(["queue", "--thread", threadID, "--message=" + prompt, "--resume"])
            defer { cli.close() }
            let ack = try cli.sharedQueueID(threadID: threadID)
            receipt.submissionID = ack.id
            receipt.needsOpen = ack.needsOpen
            // The CLI assigns its own client ID. Resolve it before the user
            // switches apps. Never infer a match from similar text or timing.
            if let items = queue(rpc, threadID: threadID),
               let entry = items.first(where: { $0["id"] as? String == ack.id }),
               let clientID = entry["clientUserMessageId"] as? String {
                receipt.clientID = clientID
            }
        } else {
            receipt.needsOpen = true
            let reply: Object
            do {
                reply = try rpc.request("thread/queue/add", [
                    "threadId": threadID, "clientUserMessageId": original.clientID,
                    "input": [["type": "text", "text": prompt, "text_elements": []] as Object]
                ])
            } catch CodexTransferError.rejected { throw CodexTransferError.rejected }
            catch { throw CodexTransferError.uncertain }
            guard let queued = reply["queuedSubmission"] as? Object,
                  queued["clientUserMessageId"] as? String == original.clientID,
                  let id = queued["id"] as? String else { throw CodexTransferError.uncertain }
            receipt.submissionID = id
        }
        receipt.phase = .queued
        return receipt
    }

    private func queue(_ rpc: CodexTaskRPC, threadID: String) -> [Object]? {
        (try? rpc.request("thread/queue/list", ["threadId": threadID, "limit": 80]))?["data"] as? [Object]
    }

    // Poll all pending tasks in one process, once per distinct destination.
    func check(_ receipts: [UUID: CodexTaskReceipt]) throws -> [UUID: CodexTaskReceipt] {
        let rpc = try connection()
        defer { rpc.close() }
        let groups = Dictionary(grouping: receipts.keys, by: { receipts[$0]?.destination.threadID ?? "" })
        var updates = [UUID: CodexTaskReceipt]()
        for (threadID, ids) in groups where !threadID.isEmpty {
            guard let available = try? threads(rpc, ids: [threadID]) else { continue }
            let valid = ids.filter { id in
                guard var receipt = receipts[id] else { return false }
                guard available.contains(where: receipt.destination.matches) else {
                    receipt.phase = .uncertain
                    updates[id] = receipt
                    return false
                }
                return true
            }
            guard !valid.isEmpty else { continue }
            let queue = queue(rpc, threadID: threadID)
            var waiting = [UUID]()
            for id in valid {
                guard var receipt = receipts[id] else { continue }
                if let item = queue?.first(where: { $0["clientUserMessageId"] as? String == receipt.clientID ||
                    (receipt.submissionID != nil && $0["id"] as? String == receipt.submissionID) }) {
                    receipt.submissionID = item["id"] as? String
                    if let client = item["clientUserMessageId"] as? String { receipt.clientID = client }
                    receipt.phase = .queued
                    updates[id] = receipt
                } else { waiting.append(id) }
            }
            guard !waiting.isEmpty, let turns = try? rpc.request("thread/turns/list", [
                "threadId": threadID, "itemsView": "summary", "limit": 30, "sortDirection": "desc"
            ])["data"] as? [Object] else { continue }
            for id in waiting {
                guard var receipt = receipts[id] else { continue }
                if let turn = turns.first(where: { Self.matches($0, receipt) }),
                   let turnID = turn["id"] as? String {
                    receipt.turnID = turnID
                    switch turn["status"] as? String {
                    case "completed": receipt.phase = .review
                    case "inProgress": receipt.phase = .working
                    case "failed": receipt.phase = .failed
                    case "interrupted":
                        // A separate stdio reader sees the desktop's unfinished
                        // turn as interrupted until the desktop writes its end.
                        if let end = turn["completedAt"] as? TimeInterval, end > 0 {
                            receipt.interruptedAt = end
                            receipt.phase = .interrupted
                        } else if turns.first?["id"] as? String == turnID,
                                  let start = turn["startedAt"] as? TimeInterval,
                                  (0..<CodexTaskReceipt.trackingLimit).contains(Date().timeIntervalSince1970 - start),
                                  !(turn["durationMs"] is NSNumber) {
                            receipt.phase = .working
                        } else {
                            receipt.phase = .uncertain
                        }
                    default: receipt.phase = .uncertain
                    }
                } else if queue != nil && Date().timeIntervalSince(receipt.created) > 45 {
                    receipt.phase = .uncertain
                }
                updates[id] = receipt
            }
        }
        return updates
    }

    private static func matches(_ turn: Object, _ receipt: CodexTaskReceipt) -> Bool {
        if let id = receipt.turnID { return turn["id"] as? String == id }
        return (turn["items"] as? [Object] ?? []).contains { item in
            item["type"] as? String == "userMessage" && item["clientId"] as? String == receipt.clientID
        }
    }
}
