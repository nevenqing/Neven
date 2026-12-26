import Foundation

actor FeishuAccountChatClient: FeishuHistorySource {
    private struct Response: Decodable {
        var ok: Bool
        var data: FeishuChatClient.Page?
    }

    private let executable: URL

    init(executable: URL) {
        self.executable = executable
    }

    static func findExecutable() -> URL? {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let systemPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = systemPath.split(separator: ":").map(String.init) + [
            home + "/.npm-global/bin", "/opt/homebrew/bin", "/usr/local/bin"
        ]
        return directories
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("lark-cli") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func page(chatID: String, start: Int, end: Int, pageToken: String?) async throws -> FeishuChatClient.Page {
        var query = [
            "container_id_type": "chat", "container_id": chatID,
            "start_time": String(start), "end_time": String(end),
            "sort_type": "ByCreateTimeAsc", "page_size": "50"
        ]
        if let pageToken { query["page_token"] = pageToken }
        let data = try JSONEncoder().encode(query)
        let arguments = [
            "api", "GET", "/open-apis/im/v1/messages", "--params", String(decoding: data, as: UTF8.self),
            "--as", "user", "--format", "json"
        ]
        let output = try await Self.request(executable, arguments: arguments)
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response.self, from: output) else {
            throw FeishuFailure.invalidResponse
        }
        guard response.ok else { throw FeishuFailure.accountReadFailed }
        guard let page = response.data else { throw FeishuFailure.invalidResponse }
        return page
    }

    func download(messageID: String, item: FeishuMediaReceipt.Item, in directory: URL) async throws -> URL {
        let arguments = [
            "im", "+messages-resources-download", "--message-id", messageID, "--file-key", item.key,
            "--type", item.kind == .image ? "image" : "file", "--as", "user", "--format", "json"
        ]
        _ = try await Self.request(executable, arguments: arguments, directory: directory, timeoutSeconds: 180)
        try Task.checkCancellation()
        return try FeishuMediaStorage.onlyFile(in: directory)
    }

    enum IdentityCheck { case local, online }

    // An ordinary user-scoped GET lets the CLI rotate its own grant. Neither
    // the app's credentials nor the CLI's credentials cross this boundary.
    static func journalIdentity(_ check: IdentityCheck) async throws -> String {
        guard let cli = findExecutable() else { throw FeishuFailure.accountToolMissing }
        switch check {
        case .local:
            guard let id = try await FeishuJournalVerification.currentUserID(executable: cli) else {
                throw FeishuFailure.accountReadFailed
            }
            return id
        case .online:
            let data = try await request(cli, arguments: [
                "api", "GET", "/open-apis/authen/v1/user_info", "--as", "user", "--format", "json"
            ], timeoutSeconds: 12)
            return try verifiedUser(data)
        }
    }

    static func verifiedUser(_ data: Data) throws -> String {
        struct Reply: Decodable {
            struct User: Decodable { let open_id: String }
            let ok: Bool
            let identity: String
            let data: User
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.ok,
              reply.identity == "user", reply.data.open_id.hasPrefix("ou_") else {
            if requiresLogin(data) { throw FeishuOAuth.Failure.authorization }
            throw FeishuFailure.invalidResponse
        }
        return reply.data.open_id
    }

    // Keep only the error category. The CLI may include account IDs and
    // authorization URLs in its diagnostics. Never put those in a journal.
    static func requiresLogin(_ data: Data) -> Bool {
        struct Failure: Decodable {
            struct Reason: Decodable { let type: String }
            let error: Reason
        }
        return (try? JSONDecoder().decode(Failure.self, from: data))?.error.type == "authentication"
    }

    static func request(_ executable: URL, arguments: [String], directory: URL? = nil, timeoutSeconds: Int = 25) async throws -> Data {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { throw FeishuFailure.accountToolMissing }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let command = Process()
                let output = Pipe()
                let diagnostic = Pipe()
                command.executableURL = executable
                command.arguments = arguments
                command.currentDirectoryURL = directory
                command.standardOutput = output
                command.standardError = diagnostic
                command.standardInput = FileHandle.nullDevice

                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = [
                    executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                    environment["PATH"] ?? "/usr/bin:/bin"
                ].joined(separator: ":")
                environment["LARKSUITE_CLI_NO_UPDATE_NOTIFIER"] = "1"
                environment["LARKSUITE_CLI_NO_SKILLS_NOTIFIER"] = "1"
                command.environment = environment
                do {
                    try command.run()
                } catch {
                    continuation.resume(throwing: FeishuFailure.accountLaunchFailed)
                    return
                }

                let timeout = DispatchTime.now() + .seconds(timeoutSeconds)
                let deadline = DispatchWorkItem {
                    if command.isRunning { command.terminate() }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: timeout, execute: deadline)
                // Drain both pipes concurrently so a full stderr cannot stall stdout.
                let login = Task.detached(priority: .utility) {
                    await withCheckedContinuation { result in
                        DispatchQueue.global(qos: .utility).async {
                            result.resume(returning: requiresLogin(diagnostic.fileHandleForReading.readDataToEndOfFile()))
                        }
                    }
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                command.waitUntilExit()
                deadline.cancel()

                if command.terminationStatus == 0 {
                    continuation.resume(returning: data)
                } else if DispatchTime.now() >= timeout, command.terminationReason == .uncaughtSignal,
                          command.terminationStatus == SIGTERM {
                    continuation.resume(throwing: FeishuFailure.accountTimeout)
                } else {
                    Task {
                        if await login.value || requiresLogin(data) {
                            continuation.resume(throwing: FeishuOAuth.Failure.authorization)
                        } else {
                            continuation.resume(throwing: FeishuFailure.accountReadFailed)
                        }
                    }
                }
            }
        }
    }
}
