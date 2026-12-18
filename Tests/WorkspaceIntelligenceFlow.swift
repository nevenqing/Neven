import Foundation

private actor AlternateProvider: WorkspaceContentProvider {
    nonisolated let name = "替代服务"
    private(set) var requests = [WorkspaceAnalysisRequest.Purpose]()

    func response(for request: WorkspaceAnalysisRequest) throws -> Data {
        requests.append(request.purpose)
        switch request.purpose {
        case .workspaceQuery:
            precondition(request.schema == WorkspaceAIQuery.schema)
            return Data(#"{"categories":[],"recordIDs":[],"keywords":[],"completion":"any","createdFrom":"","createdTo":"","dueFrom":"","dueTo":"","unfiled":false,"count":false,"needsRecords":true}"#.utf8)
        case .workspaceAnswer, .workspaceSummary:
            precondition(request.schema == WorkspaceAIReply.schema)
            return Data(#"{"answer":"合成摘要","references":[],"changes":[]}"#.utf8)
        case .classification: return Data("invalid JSON".utf8)
        case .journal: throw CancellationError()
        case .journalFeishuSummary: throw CocoaError(.fileReadNoPermission)
        }
    }
}

@main
enum WorkspaceIntelligenceFlow {
    static func main() async throws {
        // Invoke this fixture itself as the personal adapter's CLI. No login,
        // real conversation, local account, installed CLI or network is used.
        let args = CommandLine.arguments
        if args.dropFirst().elementsEqual(["login", "status"]) {
            FileHandle.standardError.write(Data("Logged in using ChatGPT".utf8))
            return
        }
        if args.count > 1 {
            precondition(args[1...3] == ["-a", "never", "exec"])
            func value(_ option: String) -> String { args[args.firstIndex(of: option)! + 1] }
            precondition(value("--sandbox") == "read-only" && args.contains("--ephemeral"))
            precondition(args.contains("forced_login_method=\"chatgpt\"") && args.contains("shell_tool"))
            precondition(FileHandle.standardInput.readDataToEndOfFile() == Data("fixture".utf8))
            let schema = try String(contentsOfFile: value("--output-schema"), encoding: .utf8)
            precondition(schema == "{}")
            try JSONEncoder().encode(value("--model")).write(to: URL(fileURLWithPath: value("-o")))
            return
        }

        let id = "WorkspaceIntelligence." + UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let config = WorkspaceConfiguration.current
        try await verifySetup(config)
        let analysis = WorkspaceConfiguration.analysisKey
        let delivery = WorkspaceConfiguration.taskConnectionKey
        #if NEVEN_STANDALONE
        defaults.set(true, forKey: analysis)
        defaults.set(true, forKey: delivery)
        precondition(!config.enabled(analysis, defaults: defaults) && !config.enabled(delivery, defaults: defaults))
        precondition(WorkspaceIntelligence.provider == nil)
        #else
        precondition(config.enabled(analysis, defaults: defaults) && config.enabled(delivery, defaults: defaults))
        defaults.set(false, forKey: analysis)
        precondition(!config.enabled(analysis, defaults: defaults) && config.enabled(delivery, defaults: defaults))
        defaults.set(false, forKey: delivery)
        precondition(!config.enabled(delivery, defaults: defaults) && config.localJournalSourcesEnabled)
        let fixture = Bundle.main.executableURL!
        try await WorkspaceIntelligence.$provider.withValue(CodexContentProvider(executable: { fixture })) {
            for purpose in [WorkspaceAnalysisRequest.Purpose.journal, .journalFeishuSummary, .workspaceAnswer] {
                let model = try await WorkspaceIntelligence.run("fixture", schema: "{}", as: String.self, purpose: purpose)
                precondition(model == (purpose == .journalFeishuSummary ? "gpt-6.2-astra" : "gpt-6.2-sol"))
            }
        }
        #endif
        let provider = AlternateProvider()
        try await WorkspaceIntelligence.$provider.withValue(provider) {
            let items = (0..<121).map { i in WorkspaceAIItem(
                id: UUID(), category: "idea", title: "记录 \(i)", body: "", created: "2025-02-01",
                due: nil, completed: nil, group: nil, attachments: [], link: nil, hasAudio: false, archived: nil) }
            let result = try await WorkspaceAI.answer("合成测试", history: [], scope: .all, scopeTitle: "全部",
                                                        items: items, destinations: []) { _ in }
            precondition(result.examined == 121 && result.reply.answer == "合成摘要")
            let requests = await provider.requests
            precondition(requests == [.workspaceQuery, .workspaceAnswer, .workspaceAnswer, .workspaceSummary])
            do {
                _ = try await WorkspaceIntelligence.run("", schema: "{}", as: String.self, purpose: .classification)
                preconditionFailure()
            } catch WorkspaceIntelligenceError.invalidResponse {}
            do {
                _ = try await WorkspaceIntelligence.run("", schema: "{}", as: String.self, purpose: .journal)
                preconditionFailure()
            } catch is CancellationError {}
            do {
                _ = try await WorkspaceIntelligence.run("", schema: "{}", as: String.self, purpose: .journalFeishuSummary)
                preconditionFailure()
            } catch WorkspaceIntelligenceError.failed {}
        }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            do {
                _ = try await WorkspaceIntelligence.run("", schema: "{}", as: String.self, purpose: .workspaceQuery)
                preconditionFailure("No provider must mean no external request")
            } catch WorkspaceIntelligenceError.unavailable {}
        }
        print("PASS scoped AI provider, batched requests, no implicit fallback, independent permissions and cancellation")
    }

    static func verifySetup(_ config: WorkspaceConfiguration) async throws {
        let name = "Setup." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        let analysis = WorkspaceConfiguration.analysisKey
        let delivery = WorkspaceConfiguration.taskConnectionKey
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: suite)
        precondition(suite.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey))
        suite.removeObject(forKey: WorkspaceConfiguration.confirmJournalSourceKey)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(suite.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey))
        suite.removeObject(forKey: WorkspaceConfiguration.confirmJournalSourceKey)
        suite.set(Data([1]), forKey: "journal.wechat.dailySchedule.v1")
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(!suite.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey))
        suite.removeObject(forKey: "journal.wechat.dailySchedule.v1")
        precondition(!config.enabled(analysis, defaults: suite) && !config.enabled(delivery, defaults: suite))
        precondition(!config.allowsLegacyDefaults(suite) && suite.bool(forKey: WorkspaceConfiguration.setupHintKey))
        suite.set(true, forKey: delivery)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(config.enabled(delivery, defaults: suite) == config.allowsPersonalConnections)
        precondition(!config.enabled(analysis, defaults: suite) && !config.allowsLegacyDefaults(suite))
        suite.removePersistentDomain(forName: name)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(config.allowsLegacyDefaults(suite) == config.allowsPersonalConnections)
        precondition(config.enabled(analysis, defaults: suite) == config.allowsPersonalConnections)
        precondition(suite.object(forKey: delivery) == nil && !suite.bool(forKey: WorkspaceConfiguration.setupHintKey))
        suite.removePersistentDomain(forName: name)
        suite.set(false, forKey: analysis)
        suite.set(true, forKey: delivery)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: suite)
        precondition(suite.bool(forKey: delivery) && !suite.bool(forKey: analysis))

        var wizard = WorkspaceSetup(personal: config.allowsPersonalConnections)
        precondition(wizard.page == .home && wizard.step == nil)
        wizard.advance()
        precondition(wizard.page == .sync && wizard.step == 1)
        wizard.back()
        precondition(wizard.page == .home && wizard.step == nil)
        for (index, page) in wizard.steps.enumerated() {
            wizard.advance()
            precondition(wizard.page == page && wizard.step == index + 1)
        }
        wizard.advance()
        precondition(wizard.page == .home && wizard.step == nil)
        precondition(wizard.steps.contains(.sources) == config.allowsPersonalConnections)
        precondition(wizard.steps.contains(.feishu) == config.allowsPersonalConnections)
        precondition(wizard.steps.contains(.schedule) && wizard.steps.contains(.ai))
        let status = await CodexCLI.checkLogin {
            precondition(config.allowsPersonalConnections)
            return Bundle.main.executableURL!
        }
        precondition(status == (config.allowsPersonalConnections ? .signedIn : .notInstalled))
        let missing = await CodexCLI.checkLogin { throw CodexCLI.Unavailable() }
        precondition(missing == .notInstalled)
        print("通过：首次启动、偏好保留、引导往返、服务隔离与本地登录检查。")
    }
}
