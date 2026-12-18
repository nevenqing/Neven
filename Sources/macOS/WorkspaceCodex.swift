import Foundation

enum WorkspaceProviders {
    #if NEVEN_STANDALONE
    static let content: (any WorkspaceContentProvider)? = nil
    #else
    static let content: (any WorkspaceContentProvider)? = CodexContentProvider()
    #endif
}

#if !NEVEN_STANDALONE
/// Personal read-only adapter. Existing diary schedules retain their own
/// authorization independently of interactive analysis and task delivery.
struct CodexContentProvider: WorkspaceContentProvider {
    let name = "Codex"
    var executable: @Sendable () throws -> URL = { try CodexCLI.executable() }

    func response(for request: WorkspaceAnalysisRequest) async throws -> Data {
        let config = WorkspaceConfiguration.current
        guard request.purpose.isJournal ? config.localJournalSourcesEnabled : config.workspaceAnalysisEnabled
        else { throw WorkspaceIntelligenceError.unavailable }
        let model = request.purpose == .journalFeishuSummary ? "gpt-6.2-astra" : "gpt-6.2-sol"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suishou-ai-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        let schemaFile = folder.appendingPathComponent("schema.json")
        let inputFile = folder.appendingPathComponent("input")
        let eventsFile = folder.appendingPathComponent("events")
        let outputFile = folder.appendingPathComponent("result.json")
        try request.schema.write(to: schemaFile, atomically: true, encoding: .utf8)
        try request.prompt.write(to: inputFile, atomically: true, encoding: .utf8)
        try Data().write(to: eventsFile)
        let input = try FileHandle(forReadingFrom: inputFile)
        let events = try FileHandle(forWritingTo: eventsFile)
        defer { try? input.close(); try? events.close() }

        let process = Process()
        do { process.executableURL = try executable() }
        catch let error as CodexCLI.Unavailable { throw WorkspaceIntelligenceError.service(error.localizedDescription) }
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
                    throw WorkspaceIntelligenceError.service("Codex 等待超过 6 分钟。请重试。")
                }
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0 else {
            throw WorkspaceIntelligenceError.service(failureMessage(at: eventsFile))
        }
        do {
            return try Data(contentsOf: outputFile)
        } catch {
            throw WorkspaceIntelligenceError.service("Codex 未返回可用结果，请重试。")
        }
    }

    private func failureMessage(at events: URL) -> String {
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
#endif
