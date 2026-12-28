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
            preconditionFailure("The desktop agent may only receive the task fixture")
        }
        precondition(args.count == 1, "Unexpected desktop content request")

        let id = "WorkspaceIntelligence." + UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let config = WorkspaceConfiguration.current
        try await verifySetup(config)
        try await verifyRoutes(defaults)
        precondition(WorkspaceIntelligence.provider is SelectedContentProvider)
        try await verifyContent(defaults)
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

    static func verifyContent(_ defaults: UserDefaults) async throws {
        defaults.set("codex", forKey: "neven.ai.contentService")
        let local = AIContentService.selected(in: defaults)
        let noGrant = AIContentService.selected(journal: true, in: defaults)
        precondition(local.config == nil && noGrant.config == nil)
        let offline = SelectedContentProvider(selection: { $0 ? noGrant : local }, complete: { _,_,_ in
            preconditionFailure("Local queries must not leave the device")
        })
        try await WorkspaceIntelligence.$provider.withValue(offline) {
            let today = WorkspaceAI.day(Date())
            let records = [WorkspaceAIItem(id: UUID(), category: "idea", title: "薄荷", body: "绿植", created: today,
                               due: nil, completed: nil, group: nil, attachments: [], link: nil, hasAudio: false, archived: nil),
                           WorkspaceAIItem(id: UUID(), category: "task", title: "浇水", body: "", created: today,
                               due: today, completed: false, group: "生活", attachments: [], link: nil, hasAudio: false, archived: nil)]
            for (i, q) in ["找出和薄荷有关的笔记", "今天还有几项任务"].enumerated() {
                let result = try await WorkspaceAI.answer(q, history: [], scope: .all, scopeTitle: "全部",
                                                          items: records, destinations: []) { _ in }
                precondition(result.reply.references == [records[i].id] && result.reply.changes.isEmpty)
            }
            precondition(!offline.canWriteJournal)
        }
        let config = CaptureModelConfig(provider: .deepSeek)
        let approved = AIContentService(config: config, approval: "test", journal: false)
        let model = SelectedContentProvider(selection: { $0 ? noGrant : approved }, complete: { supplied, system, prompt in
            precondition(supplied == config && system.contains("JSON Schema") && prompt == "合成问题")
            return #"{"answer":"通过","references":[],"changes":[]}"#
        })
        try await WorkspaceIntelligence.$provider.withValue(model) {
            precondition(!model.canWriteJournal && !model.usesLocalWorkspace)
            let reply = try await WorkspaceIntelligence.run("合成问题", schema: WorkspaceAIReply.schema,
                                                            as: WorkspaceAIReply.self, purpose: .workspaceAnswer)
            precondition(reply.answer == "通过")
            do {
                _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: .journal)
                preconditionFailure("No diary permission")
            } catch WorkspaceIntelligenceError.unavailable {}
            let other = AIContentService(config: config, approval: "revoked", journal: false)
            try await WorkspaceIntelligence.$pinned.withValue(other) {
                do {
                    _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: .workspaceAnswer)
                    preconditionFailure("Do not send earlier context after switching services")
                } catch is CancellationError {}
            }
        }
        print("PASS local answers, API workspace, isolated diary grant and revocation")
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
        precondition(tools == AIInstallations())
        precondition(AITaskTarget.selected(in: defaults) == nil)
        #else
        precondition(tools.supportsTask(.codex) && tools.supportsTask(.workBuddy))
        precondition(!tools.supportsTask(.doubaoWork) && !tools.supportsTask(.workBuddyApp))
        precondition(AITaskTarget.selected(in: defaults) == .codex)
        defaults.set(AITaskTarget.doubaoWork.rawValue, forKey: AITaskTarget.key)
        precondition(AITaskTarget.selected(in: defaults) == .doubaoWork)
        defaults.set(false, forKey: WorkspaceConfiguration.taskConnectionKey)
        precondition(AITaskTarget.selected(in: defaults) == nil)
        for key in [AITaskTarget.key, WorkspaceConfiguration.taskConnectionKey] {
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
            _ = try WorkBuddyClient.envelope(Data(#"{"is_error":true,"result":"Not logged in"}"#.utf8))
            preconditionFailure()
        } catch WorkBuddyClient.Failure.login {}
        print("PASS fresh local tool detection, random attachment, zero-exit login and isolation")
        for payload in [#"{"is_error":true,"result":"{}"}"#,
                        #"{"permission_denials":["file"],"result":"{}"}"#] {
            do {
                _ = try WorkBuddyClient.envelope(Data(payload.utf8))
                preconditionFailure("Never interpret a failure as success")
            } catch is WorkBuddyClient.Failure {}
        }
        let installed = AIInstallations.scan()
        print("Local inventory (no launch): Codex=\(installed.supportsTask(.codex)), WorkBuddy=\(installed.supportsTask(.workBuddyApp)), WorkBuddy CLI=\(installed.supportsTask(.workBuddy)), DoubaoWork=\(installed.supportsTask(.doubaoWork))")
        print("PASS task-only routing and WorkBuddy validation")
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
        precondition(suite.object(forKey: analysis) == nil && !config.enabled(delivery, defaults: suite))
        precondition(!config.allowsLegacyDefaults(suite) && suite.bool(forKey: WorkspaceConfiguration.setupHintKey))
        suite.set(true, forKey: delivery)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(config.enabled(delivery, defaults: suite) == config.allowsPersonalConnections)
        precondition(suite.object(forKey: analysis) == nil && !config.allowsLegacyDefaults(suite))
        suite.removePersistentDomain(forName: name)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(config.allowsLegacyDefaults(suite) == config.allowsPersonalConnections)
        precondition(suite.object(forKey: analysis) == nil)
        precondition(suite.object(forKey: delivery) == nil && !suite.bool(forKey: WorkspaceConfiguration.setupHintKey))
        suite.removePersistentDomain(forName: name)
        suite.set(false, forKey: analysis)
        suite.set(true, forKey: delivery)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: suite)
        precondition(suite.bool(forKey: delivery) && !suite.bool(forKey: analysis))

        let pages = WorkspaceSetup.Group.allCases.flatMap(\.pages)
        precondition(pages == [.capture, .ai, .schedule, .sync, .tasks, .general])
        precondition(pages == WorkspaceSetup.Page.allCases)
        precondition(WorkspaceSetup.selection(nil) == .capture)
        precondition(WorkspaceSetup.selection("explore") == .capture)
        for page in pages { precondition(WorkspaceSetup.selection(page.rawValue) == page) }
        WorkspaceSetup.openJournal(in: suite)
        precondition(suite.string(forKey: WorkspaceSetup.selectionKey) == WorkspaceSetup.Page.schedule.rawValue)
        let status = await CodexCLI.checkLogin {
            precondition(config.allowsPersonalConnections)
            return Bundle.main.executableURL!
        }
        precondition(status == (config.allowsPersonalConnections ? .signedIn : .notInstalled))
        let missing = await CodexCLI.checkLogin { throw CodexCLI.Unavailable() }
        precondition(missing == .notInstalled)
        print("通过：首次启动、偏好保留、唯一设置入口、服务隔离与本地登录检查。")
    }
}
