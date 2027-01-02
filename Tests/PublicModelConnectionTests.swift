import Foundation

/// Run as a temporary public bundle, using the shipping provider policy but
/// neither an actual Keychain nor a live server. The other public boundary
/// tests run with the feature flag absent to verify the fail-closed path.
@main
enum PublicModelConnectionTests {
    private final class Memory: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        var vault: CaptureModelService.Vault {
            .init(read: { provider in
                precondition(provider == .compatible)
                return self.lock.withLock { self.data }
            }, write: { provider, value in
                precondition(provider == .compatible)
                self.lock.withLock { self.data = value }
            })
        }
    }

    private static func expect(_ failure: CaptureModelService.Failure, _ operation: () async throws -> Void) async throws {
        do {
            try await operation()
            preconditionFailure("expected a rejected operation")
        } catch let actual as CaptureModelService.Failure {
            precondition(actual == failure)
        }
    }

    @MainActor static func main() async throws {
        let suite = "PublicBYOK." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        precondition(PublicEdition.externalAI && CaptureModelProvider.available == [.compatible])
        let memory = Memory()
        let key = UUID().uuidString
        let endpoint = "https://model.invalid/v1/chat/completions"
        let draft = CaptureModelConfig(provider: .compatible, baseURL: endpoint + "/", model: "sample")
        let offline = CaptureModelService.Client(vault: memory.vault, suite: suite) { _ in
            fatalError("Unexpected request")
        }
        for provider in CaptureModelProvider.allCases where provider != .compatible {
            try await expect(.changed) { _ = try await offline.verify(.init(provider: provider), apiKey: key) }
        }
        for invalid in ["http://model.invalid", "https://host.invalid/?key=123", "https://user@host.invalid"] {
            var bad = draft
            bad.baseURL = invalid
            try await expect(.endpoint) { _ = try await offline.verify(bad, apiKey: key) }
        }
        precondition(CaptureModelPreferences.activeConfig(in: prefs) == nil)

        let client = CaptureModelService.Client(vault: memory.vault, suite: suite) { request in
            precondition(request.httpMethod == "POST" && request.url?.absoluteString == endpoint)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
            let data = request.httpBody!
            precondition(!String(decoding: data, as: UTF8.self).contains(key))
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(body["model"] as? String == "sample")
            let messages = body["messages"] as! [[String: String]]
            let prompt = messages.last!["content"]!
            let reply: String
            if prompt == #"严格返回 {"ok":true}"# {
                precondition(messages.count == 2 && messages.first?["content"] == "只返回一个 JSON 对象，不添加说明。")
                reply = #"{"ok":true}"#
            } else if prompt.contains("花市采购") && prompt.contains("园艺") {
                reply = #"{"items":[{"id":0,"topic":0,"confidence":"high","evidence":"薄荷","tasks":[]}]}"#
            } else {
                preconditionFailure("An unrecognized request left the device")
            }
            let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply]]]])
            return (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let verification = try await client.verify(draft, apiKey: key)
        let before = try memory.vault.read(.compatible)
        precondition(before == nil && CaptureModelPreferences.activeConfig(in: prefs) == nil)
        let config = try await client.save(verification)
        precondition(config.recipientName == "model.invalid")
        precondition(CaptureModelPreferences.activeConfig(in: prefs) == nil)
        CaptureModelPreferences.select(config, in: prefs)
        let selected = AIContentService.selected(in: prefs)
        precondition(selected.config == config)
        let metadata = try PropertyListSerialization.data(fromPropertyList: prefs.persistentDomain(forName: suite)!,
                                                           format: .xml, options: 0)
        precondition(!metadata.contains(Data(key.utf8)))
        let stored = prefs.data(forKey: PublicEdition.modelService + ".compatible")!
        precondition(!stored.contains(Data(key.utf8)))
        precondition(!CaptureModelPreferences.title && !CaptureModelPreferences.speech)
        precondition(CaptureModelPreferences.liveSpeechConfig(in: prefs) == nil)
        let grant = JournalModelAccess.Grant(config: config, sources: "both", firstDay: "2026-01-01")
        prefs.set(try JSONEncoder().encode(grant), forKey: JournalModelAccess.key)
        prefs.set("both", forKey: JournalModelAccess.sourcesKey)
        let journal = AIContentService.selected(journal: true, in: prefs)
        precondition(journal.config == nil)
        print("PASS single HTTPS provider, fixed probe, opt-in, scoped credentials, no automatic speech/notes/diary")

        let provider = SelectedContentProvider(selection: { $0 ? journal : selected }, complete: { _, _, _ in
            preconditionFailure("Public builds cannot submit journal content")
        })
        precondition(!provider.canWriteJournal)
        try await WorkspaceIntelligence.$provider.withValue(provider) {
            for purpose in [WorkspaceAnalysisRequest.Purpose.journal, .journalFeishuSummary] {
                do {
                    _ = try await WorkspaceIntelligence.run("禁止发送", schema: "{}", as: String.self, purpose: purpose)
                    preconditionFailure("Public builds cannot submit journal content")
                } catch WorkspaceIntelligenceError.unavailable {}
            }
        }

        let note = Capture(id: UUID(), text: "花市采购，明天去买薄荷", kind: .thought, link: nil,
                           createdAt: Date(), dueDate: nil, completed: false, updatedAt: Date())
        var catalog = CaptureBrowseCatalog().unifiedNotes
        catalog.sections["idea", default: []].append(.init(id: "section", name: "主题", items: [.init(id: "plant", name: "园艺")]))
        let request = ContextInsightRequest(title: "待分类", category: .idea, filter: .ideaUnsorted, records: [note])
        let local = InsightAnalysis.build(request, catalog: catalog, examples: [])
        let preview = try await ModelOrganization.preview(local, classify: true, extract: true) { system, prompt in
            try await client.complete(config, system: system, prompt: prompt, jsonObject: true)
        }
        precondition(preview.count == 1 && preview.analysis.output.choices.first?.topic == 0)
        print("PASS user-triggered classification preview and public journal restrictions")

        var other = draft
        other.baseURL = "https://different.invalid/v1"
        try await expect(.key) { _ = try await offline.verify(other, apiKey: "") }
        CaptureModelPreferences.select(nil, in: prefs)
        try await expect(.changed) { _ = try await offline.complete(config, system: "", prompt: "", jsonObject: false) }
        let resumed = try await offline.resumeSaved(config)
        precondition(resumed.approvalID != config.approvalID)
        CaptureModelPreferences.select(resumed, in: prefs)
        try await offline.remove(.compatible)
        let after = try memory.vault.read(.compatible)
        precondition(after == nil && CaptureModelPreferences.activeConfig(in: prefs) == nil)
        print("PASS endpoint binding, local switch, offline resume and removal")
    }
}
