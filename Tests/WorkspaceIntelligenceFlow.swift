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
        if args.contains("--strict-mcp-config") && !args.contains("--print") {
            // Offline simulation of the vendor's terminal UI. No links or accounts.
            precondition(!args.contains("/login") && args.contains("--tools"))
            print("Do you trust the files in this folder? 1. Trust folder only  4. No, exit")
            fflush(stdout)
            guard readLine() == "" else { exit(8) }
            if ProcessInfo.processInfo.environment["HOME"]?.hasSuffix("/interactive") == true {
                // Echo a recognized command only after the app has typed it.
                var tty = termios()
                precondition(tcgetattr(STDIN_FILENO, &tty) == 0)
                var raw = tty
                cfmakeraw(&raw)
                precondition(tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0)
                print("CodeBuddy Code v2.191.3 · ? for\u{1b}[0m shortcuts")
                fflush(stdout)
                for byte in "/login".utf8 { precondition(getchar() == Int32(byte)) }
                precondition(tcsetattr(STDIN_FILENO, TCSANOW, &tty) == 0)
                print("❯ /login Switch Tencent Cloud CodeBuddy accounts")
                fflush(stdout)
                guard readLine() == "" else { exit(10) }
            }
            print("Select login method: ❯ Log in via Chinese Site   Enter to login")
            fflush(stdout)
            guard readLine() == "" else { exit(9) }
            print("Waiting for auth...")
            fflush(stdout)
            try await Task.sleep(for: .milliseconds(300))
            print("Login successful")
            fflush(stdout)
            try await Task.sleep(for: .milliseconds(500))
            return
        }
        if args.contains("--print") {
            precondition(args.contains("--strict-mcp-config") && args.contains("--no-session-persistence"))
            if args[args.firstIndex(of: "--tools")! + 1] == "Read" {
                let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                let path = String(text.split(separator: "\n").last!)
                let file = URL(fileURLWithPath: path)
                precondition(file.lastPathComponent == "附件核对.txt" &&
                             file.deletingLastPathComponent().lastPathComponent.hasPrefix("buddy-check-"))
                let id = try String(contentsOf: file, encoding: .utf8).split(separator: " ").last!
                precondition(!text.contains(id))
                print("{\"result\":\"\(id)\"}")
                return
            }
            precondition(args[args.firstIndex(of: "--tools")! + 1].isEmpty)
            let schema = args[args.firstIndex(of: "--json-schema")! + 1]
            precondition(!args.joined().contains("私有合成记录"))
            let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            precondition(schema == "{}" ? input.contains("私有合成记录") : input.contains("ok") && schema.contains("boolean"))
            print(#"{"type":"result","structured_output":{"ok":true}}"#)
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
        try await verifyRoutes(defaults)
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

    static func verifyRoutes(_ defaults: UserDefaults) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let binary = Bundle.main.executableURL!
        for name in ["codex", "codebuddy"] {
            try fm.createSymbolicLink(at: root.appendingPathComponent(name), withDestinationURL: binary)
        }
        let tools = AIInstallations.scan(home: root, applications: [root], bins: [root])
        #if NEVEN_STANDALONE
        precondition(tools == AIInstallations() && AIContentService.selected(in: defaults) == nil)
        precondition(AITaskTarget.selected(in: defaults) == nil)
        #else
        precondition(tools.supports(.codex) && tools.supports(.workBuddy))
        precondition(!tools.supportsTask(.doubaoWork) && !tools.supportsTask(.workBuddyApp))
        precondition(AITaskTarget.selected(in: defaults) == .codex && AIContentService.selected(in: defaults) == .codex)
        defaults.set(AIContentService.workBuddy.rawValue, forKey: AIContentService.key)
        precondition(AIContentService.selected(in: defaults) == .workBuddy && AITaskTarget.selected(in: defaults) == .codex)
        precondition(AIContentService.selected(journal: true, in: defaults) == .codex)
        defaults.set(AITaskTarget.doubaoWork.rawValue, forKey: AITaskTarget.key)
        precondition(AITaskTarget.selected(in: defaults) == .doubaoWork && AIContentService.selected(in: defaults) == .workBuddy)
        defaults.set("missing", forKey: AIContentService.key)
        precondition(AIContentService.selected(in: defaults) == nil)
        defaults.set(false, forKey: WorkspaceConfiguration.taskConnectionKey)
        precondition(AITaskTarget.selected(in: defaults) == nil)
        for key in [AIContentService.key, AITaskTarget.key, WorkspaceConfiguration.taskConnectionKey] {
            defaults.removeObject(forKey: key)
        }
        var stages: [BuddyAuthorization.Event] = []
        try await BuddyAuthorization.start(command: tools.interactiveBuddy!, site: .china) { stages.append($0) }
        precondition(stages == [.chooseSite,.browser])
        stages.removeAll()
        try await BuddyAuthorization.start(command: tools.interactiveBuddy!, site: .china,
                                           home: root.appendingPathComponent("interactive")) { stages.append($0) }
        precondition(stages == [.chooseSite,.browser])
        do {
            try await BuddyAuthorization.start(command: tools.interactiveBuddy!, site: .china) { _ in throw CancellationError() }
            preconditionFailure("Cancellation must not start the browser")
        } catch is CancellationError {}
        do {
            try BuddyInstaller.verify(binary)
            preconditionFailure("A generic local executable must fail the vendor signature requirement")
        } catch BuddyInstaller.Issue.signature {}
        print("PASS offline login stages, cancellation, vendor signature rejection")
        let service = WorkBuddyClient(command: { tools.buddyCommand })
        try await service.verifyConnection()
        try await service.verifyTask()
        let desktop = AIInstallations(buddyCommand: .init(tool: binary, arguments: ["lite.mjs"]))
        precondition(desktop.interactiveBuddy == nil)
        let dedicated = AIInstallations.buddyFolder(home: root)
        try fm.createDirectory(at: dedicated, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dedicated.appendingPathComponent("codebuddy"), withDestinationURL: binary)
        let fresh = AIInstallations.scan(home: root, applications: [], bins: [])
        precondition(fresh.interactiveBuddy?.tool == dedicated.appendingPathComponent("codebuddy"))
        for status: Int32 in [0, 1] {
            do {
                _ = try WorkBuddyClient.validated(Data(), errors: Data("401 Authentication required. Please use /login".utf8), status: status)
                preconditionFailure("401 must never reach JSON parser")
            } catch WorkBuddyClient.Failure.login {}
        }
        let normal = Data(#"{"result":"说明 /login 的含义"}"#.utf8)
        let checked = try WorkBuddyClient.validated(normal, errors: Data(), status: 0)
        precondition(checked == normal)
        do {
            _ = try WorkBuddyClient.structured(Data(#"{"is_error":true,"result":"Not logged in"}"#.utf8))
            preconditionFailure()
        } catch WorkBuddyClient.Failure.login {}
        print("PASS fresh local tool detection, structured probe, random attachment, zero-exit login and isolation")
        let data = try await service.analyze(.init(purpose: .workspaceAnswer, prompt: "私有合成记录", schema: "{}"))
        let decoded = try JSONDecoder().decode([String: Bool].self, from: data)
        precondition(decoded["ok"] == true)
        for payload in [#"{"is_error":true,"result":"{}"}"#, #"{"result":"not json"}"#,
                        #"{"permission_denials":["file"],"result":"{}"}"#] {
            do {
                _ = try WorkBuddyClient.structured(Data(payload.utf8))
                preconditionFailure("Never interpret a failure as success")
            } catch is WorkBuddyClient.Failure {}
        }
        let installed = AIInstallations.scan()
        print("Local inventory (no launch): Codex=\(installed.supports(.codex)), WorkBuddy=\(installed.supportsTask(.workBuddyApp)), WorkBuddy CLI=\(installed.supports(.workBuddy)), DoubaoWork=\(installed.supportsTask(.doubaoWork))")
        print("PASS independently persisted routes, journal consent, WorkBuddy stdin and structured responses")
        #endif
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
