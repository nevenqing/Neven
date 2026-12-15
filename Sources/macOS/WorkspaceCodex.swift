import Foundation

struct IdeaSortFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum WorkspaceCodex {
    static let model = "gpt-6.2-sol"

    private static func executable() throws -> URL {
        let manager = FileManager.default
        let bundlePaths = ["/Applications", manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        let candidates = bundlePaths.map {
            $0 + "/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        } + ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = candidates.first(where: { manager.isExecutableFile(atPath: $0) }) else {
            throw IdeaSortFailure("找不到 Codex。请安装并登录 Mac 版 Codex 后重试。")
        }
        return URL(fileURLWithPath: path)
    }

    static func run<Response: Decodable>(_ prompt: String, schema: String, as type: Response.Type, model: String = WorkspaceCodex.model) async throws -> Response {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suishou-ai-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        let schemaFile = folder.appendingPathComponent("schema.json")
        let inputFile = folder.appendingPathComponent("input")
        let eventsFile = folder.appendingPathComponent("events")
        let outputFile = folder.appendingPathComponent("result.json")
        try schema.write(to: schemaFile, atomically: true, encoding: .utf8)
        try prompt.write(to: inputFile, atomically: true, encoding: .utf8)
        try Data().write(to: eventsFile)
        let input = try FileHandle(forReadingFrom: inputFile)
        let events = try FileHandle(forWritingTo: eventsFile)
        defer { try? input.close(); try? events.close() }

        let process = Process()
        process.executableURL = try executable()
        process.currentDirectoryURL = folder
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "TMPDIR": FileManager.default.temporaryDirectory.path
        ]
        process.arguments = [
            "-a", "never", "exec", "--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check",
            "--disable", "shell_tool", "--disable", "apps", "--disable", "plugins", "--disable", "in_app_browser", "--disable", "multi_agent",
            "--enable", "omit_skill_descriptions",
            "-c", "forced_login_method=\"chatgpt\"", "-c", "model_reasoning_effort=\"high\"",
            "-c", "web_search=\"disabled\"", "--sandbox", "read-only", "--model", model,
            "--output-schema", schemaFile.path, "-o", outputFile.path, "--json", "-"
        ]
        process.standardInput = input
        process.standardOutput = events
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let started = ContinuousClock.now
        do {
            while process.isRunning {
                try await Task.sleep(for: .milliseconds(250))
                if started.duration(to: .now) > .seconds(360) {
                    throw IdeaSortFailure("Codex 等待超过 6 分钟。请重试。")
                }
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0 else {
            throw IdeaSortFailure(failureMessage(at: eventsFile))
        }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: outputFile))
        } catch {
            throw IdeaSortFailure("Codex 未返回可用结果，请重试。")
        }
    }

    private static func failureMessage(at events: URL) -> String {
        let output = (try? String(contentsOf: events, encoding: .utf8))?.lowercased() ?? ""
        if output.contains("usage limit") || output.contains("rate limit") || output.contains("quota") {
            return "Codex 额度暂不可用。请在 Codex 中查看额度后重试。"
        }
        if output.contains("login") || output.contains("unauthorized") || output.contains("401") || output.contains("authenticate") {
            return "Codex 登录已失效。请使用 ChatGPT 登录 Codex 后重试。"
        }
        return "Codex 请求失败。请检查网络与 Codex 中的模型可用性后重试。"
    }
}
