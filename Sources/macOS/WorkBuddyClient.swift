import Foundation

/// Use the provider's print interface. The user's text always travels over stdin.
/// All temporary files are private and the work directory never contains the prompt.
struct WorkBuddyClient: Sendable {
    var command: @Sendable () -> AIInstallations.Command? = { AIInstallations.scan().buddyCommand }

    enum Failure: LocalizedError, Equatable {
        case missing, incompatible, unavailable, login, timedOut, invalid, tooLarge, denied, unreadable
        var errorDescription: String? {
            switch self {
            case .missing: "没有找到 WorkBuddy 的运行工具。请重新连接或选择「复制并打开」。"
            case .incompatible: "当前 WorkBuddy 版本缺少必要选项，请升级或使用「复制并打开」。"
            case .unavailable: "WorkBuddy 未返回结果，请检查登录、网络与可用额度。"
            case .login: "WorkBuddy 需要授权。请到「设置 → 任务与连接」连接 WorkBuddy。"
            case .timedOut: "WorkBuddy 等待超时，请先核对执行结果。"
            case .invalid: "WorkBuddy 返回格式有误，请重试。"
            case .tooLarge: "WorkBuddy 输出过长，已停止读取。"
            case .unreadable: "无法核实 WorkBuddy 是否读到测试附件。请检查文件读取权限，或选择「复制并打开」。"
            case .denied: "WorkBuddy 需要交互授权，请改用「复制并打开」在应用内确认。"
            }
        }
    }

    // The identifier is present only in the attachment. A text reply alone
    // cannot mark a task connection as verified. Never use a user's actual files.
    func verifyTask() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("buddy-check-" + UUID().uuidString)
        let job = root.appendingPathComponent("job")
        try files.createDirectory(at: job, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let file = root.appendingPathComponent("附件核对.txt")
        let number = String(UUID().uuidString.prefix(8))
        try "取货编号 \(number)".write(to: file, atomically: true, encoding: .utf8)
        let question = "只用 Read 读取下方指定的测试附件，仅返回文件里的取货编号。不能读取请说未读取。\n\n本机附件\n" + file.path
        let response = try await execute(question, directory: job, probe: true, attachmentFolder: root)
        guard response.uppercased().contains(number) else { throw Failure.unreadable }
    }

    func execute(_ text: String, directory: URL, probe: Bool = false, attachmentFolder: URL? = nil,
                 resultConnector: String? = nil) async throws -> String {
        let output = try await run(text, directory: directory, probe: probe, attachmentFolder: attachmentFolder, resultConnector:resultConnector)
        let result = try Self.envelope(output)
        guard let value = (result["result"] ?? result["response"]) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        return value
    }

    // Some releases return exit 0 and write only an authentication
    // diagnostic on stderr. Never interpret model text as a login prompt.
    static func diagnostic(_ diagnostic: String) -> Failure {
        let text = diagnostic.lowercased()
        if text.contains("unknown option") || text.contains("unknown argument") { return .incompatible }
        if ["authentication required", "not logged in", "/login", "unauthorized", "login required",
            "please log in", "please login", "请先登录", "未登录", "登录已过期", "需要登录"].contains(where: text.contains) {
            return .login
        }
        return .unavailable
    }

    static func validated(_ data: Data, errors: Data, status: Int32) throws -> Data {
        let empty = data.allSatisfy { [9, 10, 13, 32].contains($0) }
        if status != 0 || empty {
            let message = String(decoding: errors.prefix(16000) + data.prefix(4096), as: UTF8.self)
            throw diagnostic(message)
        }
        if (try? JSONSerialization.jsonObject(with: data)) == nil {
            let message = String(decoding: errors.prefix(16000) + data.prefix(4096), as: UTF8.self)
            if case .login = diagnostic(message) { throw Failure.login }
            throw Failure.invalid
        }
        return data
    }

    static func envelope(_ data: Data) throws -> [String: Any] {
        let value = try? JSONSerialization.jsonObject(with: data)
        let object: [String: Any]
        if let events = value as? [[String: Any]] {
            guard let last = events.last, last["type"] as? String == "result" else { throw Failure.invalid }
            object = last
        } else if let single = value as? [String: Any] {
            object = single
        } else { throw Failure.invalid }
        if let denied = object["permission_denials"] as? [Any], !denied.isEmpty { throw Failure.denied }
        guard object["is_error"] as? Bool != true, object["error"] == nil || object["error"] is NSNull,
              object["type"] as? String != "error" else {
            throw diagnostic(String(describing: object))
        }
        return object
    }

    private func run(_ input: String, directory: URL, probe: Bool, attachmentFolder: URL?, resultConnector: String?) async throws -> Data {
        guard WorkspaceConfiguration.current.allowsPersonalConnections, let command = command() else { throw Failure.missing }
        try Task.checkCancellation()
        if command.tool == AIInstallations.buddyFolder().appendingPathComponent("codebuddy") {
            do { try BuddyInstaller.verify(command.tool) }
            catch { throw Failure.incompatible }
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("neven-request-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("input")
        try Data(input.utf8).write(to: source)
        let stdin = try FileHandle(forReadingFrom: source)
        defer { try? stdin.close() }
        let stdout = try Self.output(root, name: "output")
        defer { try? stdout.close() }
        let stderr = try Self.output(root, name: "errors")
        defer { try? stderr.close() }
        let process = Process()
        process.executableURL = command.tool
        process.currentDirectoryURL = directory
        process.environment = [
            "HOME": fm.homeDirectoryForCurrentUser.path, "TMPDIR": fm.temporaryDirectory.path,
            "PATH": command.tool.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        ]
        var args = ["--print", "--output-format", "json", "--strict-mcp-config", "--no-session-persistence",
                    "--setting-sources", "user", "--permission-mode", "default"]
        if !probe, let resultConnector {
            // Load only the signed NowDot adapter for this run. Keep the credential off argv.
            let config = root.appendingPathComponent("return.json")
            try Data(resultConnector.utf8).write(to:config,options:.atomic)
            args += ["--mcp-config",config.path,"--allowedTools","mcp__nowdot__report_result"]
        }
        if let attachmentFolder {
            let path = attachmentFolder.resolvingSymlinksInPath().path
            guard path.hasPrefix(fm.temporaryDirectory.resolvingSymlinksInPath().path + "/buddy-"),
                  path.range(of: #"^/[A-Za-z0-9_/.-]+$"#, options: .regularExpression) != nil else { throw Failure.denied }
            args += ["--add-dir", path, "--allowedTools", "Read(/\(path)/**)"]
        }
        if probe {
            args += ["--tools", "Read", "--max-turns", "3", "--settings", #"{"disableAllHooks":true}"#]
        }
        process.arguments = command.arguments + args
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try Task.checkCancellation()
        do { try process.run() } catch { throw Failure.missing }
        let deadline = ContinuousClock.now.advanced(by: .seconds(probe ? 90 : 1800))
        do {
            while process.isRunning {
                try await Task.sleep(for: .milliseconds(200))
                if ContinuousClock.now > deadline { throw Failure.timedOut }
                if try stdout.offset() + stderr.offset() > 12_000_000 { throw Failure.tooLarge }
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        try Task.checkCancellation()
        guard try stdout.offset() + stderr.offset() <= 12_000_000 else { throw Failure.tooLarge }
        try stdout.seek(toOffset: 0)
        let data = try stdout.readToEnd() ?? Data()
        try stderr.seek(toOffset: 0)
        return try Self.validated(data, errors: stderr.read(upToCount: 16000) ?? Data(), status: process.terminationStatus)
    }

    private static func output(_ root: URL, name: String) throws -> FileHandle {
        let url = root.appendingPathComponent(name)
        try Data().write(to: url)
        return try FileHandle(forUpdating: url)
    }
}
