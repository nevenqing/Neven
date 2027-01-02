import Foundation

/// A non-network response whose transport can be inspected without a browser or real URL.
private final class PublicPreviewFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var count = 0
    static var requests: Int { lock.withLock { count } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.count += 1 }
        let reply = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "text/html"])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<title>Preview fixture</title>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Exercise the real privacy boundaries on local disposable stores. No user CloudKit,
/// network transport, shortcut, defaults domain or login Keychain is needed.
@main enum PublicEditionTests {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let personal = directory.appendingPathComponent("SuishouInbox")
        let local = directory.appendingPathComponent(NevenStorage.folder)
        let suite = "PublicBoundaryTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        precondition(PublicEdition.base == "com.neven.bracketlist")
        precondition(PublicEdition.phone == "com.neven.bracketlist.mobile")
        precondition(PublicEdition.captureGroup == "group.com.neven.bracketlist.mobile.capture")
        precondition(PublicEdition.cloudContainer == "iCloud.com.neven.bracketlist")
        precondition(PublicEdition.phoneScheme == "bracketlist" && PublicEdition.watchScheme == "bracketlist-watch")
        precondition(PublicEdition.macScheme == "bracketlist-mac")
        precondition(PublicEdition.modelService == "com.neven.bracketlist.capture-model.v1")
        precondition(NevenStorage.folder == "BracketList")
        precondition(WorkspaceSetup.selection("tasks") == .capture)
        precondition(WorkspaceSetup.Group.allCases.flatMap(\.pages) == [.capture, .phone, .watch, .sources, .schedule, .ai, .sync, .privacy, .general])

        let original = personal.appendingPathComponent("captures.json")
        let originalStore = CaptureStore(fileURL: original)
        precondition(originalStore.add("personal fixture", kindOverride: .thought) != nil)
        let bytes = try Data(contentsOf: original)
        let file = local.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        precondition(store.records.isEmpty)
        let bookmark = try personal.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        preferences.set(bookmark, forKey: "recordsSync.folderBookmark")
        preferences.set("personal", forKey: "recordsSync.folderName")
        let sync = CaptureFolderSync(store: store, preferences: preferences)
        precondition(!sync.usingCloudKit && sync.folderName == nil && sync.legacyFolderName == nil)
        sync.resumeLegacyFolder()
        sync.connect(to: personal)
        sync.syncNow()
        precondition(sync.folderName == nil && !sync.usingCloudKit)
        for kind in [CaptureKind.thought, .task, .article] {
            precondition(store.add("public fixture \(kind)", kindOverride: kind) != nil)
        }
        let copy = CaptureStore(fileURL: file)
        precondition(copy.records.count == 3)
        precondition(copy.records.allSatisfy { $0.text.contains("public fixture") })
        let after = try Data(contentsOf: original)
        precondition(bytes == after)
        print("PASS independent records, legacy folders refused, no automatic sync")

        precondition(!PublicEdition.externalAI)
        let vault = CaptureModelService.Vault(read: { _ in fatalError("unexpected Keychain read") },
                                               write: { _, _ in fatalError("unexpected Keychain write") })
        let client = CaptureModelService.Client(vault: vault, suite: suite) { _ in fatalError("unexpected model request") }
        for provider in CaptureModelProvider.allCases {
            let draft = CaptureModelConfig(provider: provider)
            let encoded = try JSONEncoder().encode(draft)
            for key in ["com.neven.suishouinbox.capture-model.v1", PublicEdition.modelService] {
                preferences.set(encoded, forKey: key + "." + provider.rawValue)
            }
            preferences.set(provider.rawValue, forKey: CaptureModelPreferences.providerKey)
            precondition(CaptureModelPreferences.activeConfig(in: preferences) == nil)
            do {
                _ = try await client.verify(draft, apiKey: "")
                fatalError("unreviewed provider activated")
            } catch CaptureModelService.Failure.changed {}
        }
        print("PASS public local mode rejects stored connections before Keychain or network access")

        // Set the process-local argument domain only. Leave on-disk preferences untouched.
        let domain = UserDefaults.argumentDomain
        let defaults = UserDefaults.standard
        let originalDomain = defaults.volatileDomain(forName: domain)
        defer { defaults.setVolatileDomain(originalDomain, forName: domain) }
        let url = URL(string: "https://example.org/fixture")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PublicPreviewFixture.self]
        for (allowed, expectedRequests) in [(false, 0), (true, 1), (false, 1)] {
            defaults.setVolatileDomain([LinkPreviewPolicy.key: allowed], forName: domain)
            let preview = await SharePreview.fetch(url, configuration: config)
            precondition(PublicPreviewFixture.requests == expectedRequests)
            precondition(preview?.title == (allowed ? "Preview fixture" : nil))
        }
        print("PASS no URL request before preview opt-in or after revocation")
    }
}
