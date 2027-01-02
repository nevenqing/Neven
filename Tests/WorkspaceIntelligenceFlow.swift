import Foundation

private actor AlternateProvider: WorkspaceContentProvider {
    private(set) var requests = [WorkspaceAnalysisRequest.Purpose]()

    func response(for request: WorkspaceAnalysisRequest) throws -> Data {
        requests.append(request.purpose)
        switch request.purpose {
        case .classification: return Data("invalid JSON".utf8)
        case .journal: throw CancellationError()
        case .journalFeishuSummary: throw CocoaError(.fileReadNoPermission)
        }
    }
}

@main
enum WorkspaceIntelligenceFlow {
    static func main() async throws {
        let id = "WorkspaceIntelligence." + UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let config = WorkspaceConfiguration.current
        verifySetup(config)
        try verifyConnectorInventory()
        precondition(WorkspaceIntelligence.provider is SelectedContentProvider)
        try await verifyContent(defaults)
        let provider = AlternateProvider()
        try await WorkspaceIntelligence.$provider.withValue(provider) {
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
            let requests = await provider.requests
            precondition(requests == [.classification, .journal, .journalFeishuSummary])
        }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            do {
                _ = try await WorkspaceIntelligence.run("", schema: "{}", as: String.self, purpose: .classification)
                preconditionFailure("No provider must mean no external request")
            } catch WorkspaceIntelligenceError.unavailable {}
        }
        print("PASS scoped classification and journal requests, no implicit fallback, independent permissions and cancellation")
    }

    static func verifyContent(_ defaults: UserDefaults) async throws {
        defaults.set("codex", forKey: "neven.ai.contentService")
        let local = AIContentService.selected(in: defaults)
        let noGrant = AIContentService.selected(journal: true, in: defaults)
        precondition(local.config == nil && noGrant.config == nil)
        let offline = SelectedContentProvider(selection: { $0 ? noGrant : local }, complete: { _,_,_ in
            preconditionFailure("Local records must not leave the device")
        })
        try await WorkspaceIntelligence.$provider.withValue(offline) {
            for purpose in [WorkspaceAnalysisRequest.Purpose.classification, .journal, .journalFeishuSummary] {
                do {
                    _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: purpose)
                    preconditionFailure("Unconfigured services must not receive data")
                } catch WorkspaceIntelligenceError.unavailable {}
            }
            precondition(!offline.canWriteJournal)
        }
        let config = CaptureModelConfig(provider: .deepSeek)
        let approved = AIContentService(config: config, approval: "test", journal: false)
        let model = SelectedContentProvider(selection: { $0 ? noGrant : approved }, complete: { supplied, system, prompt in
            precondition(supplied == config && system.contains("JSON Schema") && prompt == "分类示例")
            return #"{"groups":["园艺"]}"#
        })
        try await WorkspaceIntelligence.$provider.withValue(model) {
            precondition(!model.canWriteJournal)
            struct MergePlan: Decodable { let groups: [String] }
            let reply = try await WorkspaceIntelligence.run("分类示例", schema: #"{"type":"object"}"#,
                                                            as: MergePlan.self, purpose: .classification)
            precondition(reply.groups == ["园艺"])
            do {
                _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: .journal)
                preconditionFailure("No diary permission")
            } catch WorkspaceIntelligenceError.unavailable {}
            let other = AIContentService(config: config, approval: "revoked", journal: false)
            try await WorkspaceIntelligence.$pinned.withValue(other) {
                do {
                    _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: .classification)
                    preconditionFailure("Do not send earlier context after switching services")
                } catch is CancellationError {}
            }
        }
        print("PASS local-only isolation, classification API, separate diary grant and revocation")
    }

    static func verifyConnectorInventory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let binary = Bundle.main.executableURL!
        let codex = root.appendingPathComponent("codex")
        try fm.createSymbolicLink(at: codex, withDestinationURL: binary)
        // A CLI installation alone is not a WorkBuddy desktop connection.
        try fm.createSymbolicLink(at: root.appendingPathComponent("codebuddy"), withDestinationURL: binary)
        let tools = AIInstallations.scan(home: root, applications: [root], bins: [root])
        if WorkspaceConfiguration.current.allowsPersonalConnections {
            precondition(tools.codex == codex && tools.workBuddy == nil)
        } else {
            precondition(tools == AIInstallations())
        }
        print("PASS read-only connector inventory without login or task delivery")
    }

    static func verifySetup(_ config: WorkspaceConfiguration) {
        let name = "Setup." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        let analysis = "neven.connections.workspaceAnalysis"
        let delivery = "neven.connections.taskDelivery"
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
        precondition(suite.object(forKey: analysis) == nil && suite.object(forKey: delivery) == nil)
        precondition(!config.allowsLegacyDefaults(suite) && suite.bool(forKey: WorkspaceConfiguration.setupHintKey))
        suite.set(true, forKey: delivery)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: true, defaults: suite)
        precondition(suite.bool(forKey: delivery))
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
        let visible = WorkspaceSetup.Page.allCases.filter { config.allowsPersonalConnections || $0 != .permissions }
        precondition(pages == visible)
        precondition(WorkspaceSetup.selection("permissions") == (config.allowsPersonalConnections ? .permissions : .capture))
        precondition(WorkspaceSetup.selection("tasks") == .capture)
        precondition(WorkspaceSetup.Group.allCases.map(\.rawValue) == ["主动收集", "自动收集", "智能服务", "数据与偏好"])
        precondition(WorkspaceSetup.Page.allCases == [.capture, .phone, .watch, .sources, .schedule, .ai, .sync, .permissions, .privacy, .general])
        precondition(WorkspaceSetup.selection(nil) == .capture)
        precondition(WorkspaceSetup.selection("explore") == .capture)
        for page in pages { precondition(WorkspaceSetup.selection(page.rawValue) == page) }
        WorkspaceSetup.openJournal(in: suite)
        precondition(suite.string(forKey: WorkspaceSetup.selectionKey) == WorkspaceSetup.Page.schedule.rawValue)
        print("PASS first launch, preserved preferences, settings groups and permission isolation")
    }
}
