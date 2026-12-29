import Foundation
import Security

enum CaptureModelProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepSeek, qwen, glm, compatible
    /// One shared policy for the picker, restored preferences and connection tests.
    static var available: [Self] {
        #if BRACKET_PUBLIC_CN
        PublicEdition.externalAI ? [.compatible] : []
        #else
        allCases
        #endif
    }

    var id: Self { self }
    var name: String {
        switch self {
        case .deepSeek: "DeepSeek"
        case .qwen: "通义千问"
        case .glm: "智谱 GLM"
        #if BRACKET_PUBLIC_CN
        case .compatible: "自定义 API"
        #else
        case .compatible: "自定义兼容接口"
        #endif
        }
    }
    var defaultBaseURL: String {
        switch self {
        case .deepSeek: "https://api.deepseek.com"
        case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .glm: "https://open.bigmodel.cn/api/paas/v4"
        case .compatible: ""
        }
    }
    var defaultModel: String {
        switch self {
        case .deepSeek: "deepseek-flash"
        case .qwen: "qwen-plus"
        case .glm: "glm-4.7-flash"
        case .compatible: ""
        }
    }
    var keyManagementURL: URL? {
        switch self {
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")
        case .qwen: URL(string: "https://bailian.console.aliyun.com/cn-beijing/settings/api-key")
        case .glm: URL(string: "https://bigmodel.cn/usercenter/proj-mgmt/apikeys")
        case .compatible: nil
        }
    }
    #if BRACKET_PUBLIC_CN
    fileprivate static let namespace = PublicEdition.modelService
    #elseif NEVEN_STANDALONE
    fileprivate static let namespace = "com.neven.suishouinbox.standalone.capture-model.v1"
    #else
    fileprivate static let namespace = "com.neven.suishouinbox.capture-model.v1"
    #endif
    fileprivate var settingsKey: String { Self.namespace + "." + rawValue }
}

/// Public metadata only. Rendering the preferences never reads a secret or opens a Keychain prompt.
struct CaptureModelConfig: Codable, Equatable, Sendable {
    var provider: CaptureModelProvider
    var baseURL: String
    var model: String
    // Old connections did not grant access to workspace conversations or journals.
    // Keep their credentials readable without upgrading their scope implicitly.
    fileprivate(set) var approvalID: UUID?

    init(provider: CaptureModelProvider, baseURL: String? = nil, model: String? = nil) {
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.model = model ?? provider.defaultModel
    }

    var recipientName: String {
        #if BRACKET_PUBLIC_CN
        URL(string: baseURL)?.host ?? provider.name
        #else
        provider.name
        #endif
    }

    fileprivate func normalized() throws -> Self {
        guard CaptureModelProvider.available.contains(provider) else { throw CaptureModelService.Failure.changed }
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") { base.removeLast("/chat/completions".count) }
        guard (provider == .compatible || base == provider.defaultBaseURL),
              base.utf8.count <= 2048, !base.contains("\\"), !base.contains("%"),
              let url = URL(string: base, encodingInvalidCharacters: false),
              url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, (1...65535).contains(url.port ?? 443),
              !url.pathComponents.contains(where: { $0 == ".." || $0 == "." })
        else { throw CaptureModelService.Failure.endpoint }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 256,
              model.rangeOfCharacter(from: .controlCharacters) == nil else { throw CaptureModelService.Failure.model }
        var result = self
        result.baseURL = base
        result.model = model
        return result
    }
}

enum CaptureModelService {
    enum Failure: LocalizedError {
        case endpoint, model, key, changed, storage, authorization, balance, limited, redirect
        case invalidResponse, interrupted, timeout, network, unavailable
        var errorDescription: String? {
            switch self {
            case .endpoint: "请使用有效的 HTTPS 接口地址，去掉账号、查询参数和片段。"
            case .model: "请检查接口地址和模型名称。"
            case .key: "请输入有效的 API Key。更换接口地址时需重新填写。"
            case .changed: "模型配置已更改，请重试。"
            case .storage: "无法访问本机钥匙串，请解锁设备后重试。"
            case .authorization: "验证未通过，请检查 API Key 和模型权限。"
            case .balance: "模型服务余额不足，请检查账号额度。"
            case .limited: "请求过于频繁，请稍后再试。"
            case .redirect: "接口要求跳转，已停止请求。请填写最终接口地址。"
            case .invalidResponse: "未收到有效结果，请检查模型是否支持对话和 JSON 输出。"
            case .interrupted: "模型未完成回复，请缩短内容后重试。"
            case .timeout: "模型响应超时，请稍后重试。"
            case .network: "无法连接到模型服务，请检查网络和接口地址。"
            case .unavailable: "模型服务暂时不可用，请稍后重试。"
            }
        }
    }

    private static let client = Client()

    #if os(macOS)
    @TaskLocal static var unattended = false

    static func resetSession() { client.session.clear() }

    // Only the foreground host may request a one-time migration of the old
    // login Keychain ACL. No model request or change of consent is involved.
    static func prepareForAutomation(_ value: CaptureModelConfig) async -> Bool {
        await client.prepareForAutomation(value)
    }

    // Login Keychain is file-based. A scheduled read must never leave a
    // password panel waiting overnight. Limit the legacy UI switch to one
    // synchronous lookup and restore its original value before any await.
    private static let lookupLock = NSLock()
    static func withoutKeychainUI(_ lookup: () -> OSStatus) -> OSStatus {
        lookupLock.withLock {
            var enabled: DarwinBoolean = false
            guard SecKeychainGetUserInteractionAllowed(&enabled) == errSecSuccess else {
                return errSecInteractionNotAllowed
            }
            guard enabled.boolValue else { return lookup() }
            guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                return errSecInteractionNotAllowed
            }
            defer { _ = SecKeychainSetUserInteractionAllowed(true) }
            return lookup()
        }
    }

    // Keep one credential in RAM, never in preferences or on disk outside
    // Keychain. Invalidation can happen while a foreground prompt is open.
    fileprivate final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Credential?
        private var revision: UInt64 = 0

        func clear() {
            lock.withLock { current = nil; revision &+= 1 }
        }

        func lookup(_ value: CaptureModelConfig, read: () throws -> Credential) throws -> Credential {
            let (cached, before) = lock.withLock { (current, revision) }
            if let cached, cached.config == value { return cached }
            let fresh = try read()
            return try lock.withLock {
                guard before == revision, fresh.config == value else { throw Failure.changed }
                current = fresh
                return fresh
            }
        }
    }
    #endif

    static func config(for provider: CaptureModelProvider, defaults: UserDefaults = .standard) -> CaptureModelConfig? {
        guard let data = defaults.data(forKey: provider.settingsKey),
              let value = try? JSONDecoder().decode(CaptureModelConfig.self, from: data),
              value.provider == provider else { return nil }
        #if BRACKET_PUBLIC_CN
        // Public installations never had an implicit or legacy grant.
        guard value.approvalID != nil else { return nil }
        #endif
        return try? value.normalized()
    }

    static func verify(_ config: CaptureModelConfig, apiKey: String) async throws -> Verification {
        try await client.verify(config, apiKey: apiKey)
    }

    static func activate(_ verification: Verification) async throws -> CaptureModelConfig {
        try await client.save(verification)
    }

    static func resumeSaved(_ config: CaptureModelConfig) async throws -> CaptureModelConfig {
        try await client.resumeSaved(config)
    }

    static func remove(_ provider: CaptureModelProvider) async throws {
        try await client.remove(provider)
    }

    static func complete(_ config: CaptureModelConfig, system: String, prompt: String,
                         jsonObject: Bool = false,
                         stillAuthorized: @Sendable () -> Bool = { true }) async throws -> String {
        try await client.complete(config, system: system, prompt: prompt, jsonObject: jsonObject,
                                  stillAuthorized: stillAuthorized)
    }

    static func transcribePreview(_ value: CaptureModelConfig, pcm16: Data) async throws -> String {
        try await client.transcribePreview(value, pcm16: pcm16)
    }

    static func transcribeSegment(_ value: CaptureModelConfig, pcm16: Data, startedAt: Date) async throws -> String {
        try await client.transcribeSegment(value, pcm16: pcm16, startedAt: startedAt)
    }

    /// Bind the destination to the credential inside the Keychain, independently of editable preferences.
    fileprivate struct Credential: Codable, Sendable {
        let config: CaptureModelConfig
        let key: String
    }

    /// A one-use result tied to the exact credential that produced the test response.
    /// The UI cannot construct a result, change the endpoint or read the stored key.
    struct Verification: Sendable {
        fileprivate let id: UUID
        fileprivate let credential: Credential
        var config: CaptureModelConfig { credential.config }
    }

    struct Vault: Sendable {
        var read: @Sendable (CaptureModelProvider) throws -> Data?
        var write: @Sendable (CaptureModelProvider, Data?) throws -> Void

        private static func query(_ provider: CaptureModelProvider) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: CaptureModelProvider.namespace,
             kSecAttrAccount as String: provider.rawValue]
        }

        static let keychain = Self(read: { provider in
            var query = query(provider)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            #if os(macOS)
            let status = unattended
                ? withoutKeychainUI { SecItemCopyMatching(query as CFDictionary, &result) }
                : SecItemCopyMatching(query as CFDictionary, &result)
            #else
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            #endif
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = result as? Data else { throw Failure.storage }
            return data
        }, write: { provider, data in
            var query = query(provider)
            guard let data else {
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
                return
            }
            var fields = [kSecValueData as String: data] as [String: Any]
            #if os(iOS)
            #if BRACKET_PUBLIC_CN
            fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #else
            // Watch voice handoff can finish while the phone is locked. Apply the
            // same policy on rotation so existing entries also gain background access.
            fields[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            #endif
            let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
            if status == errSecItemNotFound {
                query.merge(fields) { _, new in new }
                #if BRACKET_PUBLIC_CN
                query[kSecAttrLabel as String] = "括号清单 · " + provider.name
                #else
                query[kSecAttrLabel as String] = "Neven · " + provider.name
                #endif
                guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
            } else if status != errSecSuccess { throw Failure.storage }
        })
    }

    /// Network requests can overlap. A late verification may never resurrect a deleted or replaced key.
    actor Client {
        typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        private let vault: Vault
        private let defaults: UserDefaults
        private let transport: Transport
        private var verifying: [CaptureModelProvider: UUID] = [:]
        #if os(macOS)
        fileprivate nonisolated let session = Session()

        private func sessionCredential(_ value: CaptureModelConfig) throws -> Credential {
            try session.lookup(value) { try saved(value.provider) }
        }

        func prepareForAutomation(_ value: CaptureModelConfig) -> Bool {
            guard value.approvalID != nil, value == CaptureModelPreferences.activeConfig(in: defaults) else { return false }
            do {
                do {
                    _ = try CaptureModelService.$unattended.withValue(true) { try sessionCredential(value) }
                } catch Failure.storage {
                    guard !CaptureModelService.unattended else { return false }
                    // A previous ad-hoc version may still own this item. Check
                    // that Always Allow persisted independently of our cache.
                    _ = try sessionCredential(value)
                    _ = try CaptureModelService.$unattended.withValue(true) { try saved(value.provider) }
                }
                guard value == CaptureModelPreferences.activeConfig(in: defaults) else {
                    session.clear()
                    return false
                }
                return true
            } catch { return false }
        }
        #endif

        init(vault: Vault = .keychain, suite: String? = nil,
             transport: @escaping Transport = { try await fetch($0) }) {
            self.vault = vault
            self.defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
            self.transport = transport
        }

        private func saved(_ provider: CaptureModelProvider) throws -> Credential {
            guard let data = try vault.read(provider),
                  let credential = try? JSONDecoder().decode(Credential.self, from: data),
                  credential.config == config(for: provider, defaults: defaults) else { throw Failure.key }
            return credential
        }

        func verify(_ proposed: CaptureModelConfig, apiKey: String) async throws -> Verification {
            try Task.checkCancellation()
            let provider = proposed.provider
            verifying[provider] = nil
            var value = try proposed.normalized()
            var key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                let existing = try saved(provider)
                guard existing.config.baseURL == value.baseURL else { throw Failure.key }
                key = existing.key
            }
            guard !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }),
                  !value.baseURL.contains(key), !value.model.contains(key) else { throw Failure.key }
            value.approvalID = UUID()
            let credential = Credential(config: value, key: key)
            let id = UUID()
            verifying[provider] = id
            let reply = try await request(credential, system: "只返回一个 JSON 对象，不添加说明。",
                                          prompt: #"严格返回 {"ok":true}"#, jsonObject: true)
            guard (try? JSONDecoder().decode([String: Bool].self, from: Data(reply.utf8))) == ["ok": true]
            else { throw Failure.invalidResponse }
            try Task.checkCancellation()
            guard verifying[provider] == id else { throw Failure.changed }
            return Verification(id: id, credential: credential)
        }

        @discardableResult
        func save(_ verification: Verification) throws -> CaptureModelConfig {
            try Task.checkCancellation()
            let value = verification.config
            let provider = value.provider
            guard verifying[provider] == verification.id else { throw Failure.changed }
            return try persist(verification.credential)
        }

        // Reuse the verified credential locally. Rotate the grant so a previous
        // speech approval or late reply cannot carry over to the new session.
        func resumeSaved(_ value: CaptureModelConfig) throws -> CaptureModelConfig {
            try Task.checkCancellation()
            guard value.approvalID != nil else { throw Failure.changed }
            let stored = try saved(value.provider)
            guard stored.config == value else { throw Failure.changed }
            var renewed = value
            renewed.approvalID = UUID()
            return try persist(Credential(config: renewed, key: stored.key))
        }

        private func persist(_ credential: Credential) throws -> CaptureModelConfig {
            let value = credential.config
            let provider = value.provider
            let metadata = try JSONEncoder().encode(value)
            #if os(macOS)
            session.clear()
            #endif
            try vault.write(provider, JSONEncoder().encode(credential))
            verifying[provider] = nil
            defaults.set(metadata, forKey: provider.settingsKey)
            return value
        }

        func remove(_ provider: CaptureModelProvider) throws {
            try Task.checkCancellation()
            verifying[provider] = nil
            #if os(macOS)
            session.clear()
            #endif
            try vault.write(provider, nil)
            defaults.removeObject(forKey: provider.settingsKey)
        }

        func complete(_ value: CaptureModelConfig, system: String, prompt: String, jsonObject: Bool,
                      stillAuthorized: @Sendable () -> Bool = { true }) async throws -> String {
            func isActive() -> Bool { stillAuthorized() && value == CaptureModelPreferences.activeConfig(in: defaults) }
            try Task.checkCancellation()
            guard isActive() else { throw Failure.changed }
            #if os(macOS)
            let credential = try sessionCredential(value)
            #else
            let credential = try saved(value.provider)
            #endif
            // Keychain access can block while the user switches back to local.
            guard value == credential.config, isActive() else { throw Failure.changed }
            do {
                let text = try await request(credential, system: system, prompt: prompt, jsonObject: jsonObject)
                guard isActive() else { throw Failure.changed }
                return text
            } catch Failure.authorization {
                #if os(macOS)
                session.clear()
                #endif
                throw Failure.authorization
            }
        }

        private func perform(_ request: URLRequest) async throws -> Data {
            #if BRACKET_PUBLIC_CN
            guard PublicEdition.externalAI else { throw Failure.changed }
            #endif
            try Task.checkCancellation()
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport(request)
                try Task.checkCancellation()
            } catch let failure as Failure { throw failure }
            catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                if (error as? URLError)?.code == .timedOut { throw Failure.timeout }
                throw Failure.network
            }
            guard response.url == request.url else { throw Failure.redirect }
            switch response.statusCode {
            case 200: break
            case 300..<400: throw Failure.redirect
            case 401, 403: throw Failure.authorization
            case 402: throw Failure.balance
            case 400, 404, 422: throw Failure.model
            case 429: throw Failure.limited
            default: throw Failure.unavailable
            }
            return data
        }

        func transcribePreview(_ value: CaptureModelConfig, pcm16: Data) async throws -> String {
            try await recognizeSpeech(value, pcm16: pcm16, segmentStart: nil)
        }

        func transcribeSegment(_ value: CaptureModelConfig, pcm16: Data, startedAt: Date) async throws -> String {
            try await recognizeSpeech(value, pcm16: pcm16, segmentStart: startedAt)
        }

        private func recognizeSpeech(_ value: CaptureModelConfig, pcm16: Data, segmentStart: Date?) async throws -> String {
            func authorized() -> Bool {
                if let segmentStart {
                    return CaptureModelPreferences.daySpeechConfig(startedAt: segmentStart, in: defaults) == value
                }
                return CaptureModelPreferences.liveSpeechConfig(in: defaults) == value
            }
            try Task.checkCancellation()
            guard authorized() else { throw Failure.changed }
            guard !pcm16.isEmpty, pcm16.count.isMultiple(of: 2),
                  pcm16.count <= 32000 * (segmentStart == nil ? 8 : 120) else {
                throw Failure.invalidResponse
            }
            let credential = try saved(.deepSeek)
            guard credential.config == value else { throw Failure.changed }
            let boundary = UUID().uuidString
            var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
            func write<T: FixedWidthInteger>(_ value: T) {
                withUnsafeBytes(of: value.littleEndian) { body.append(contentsOf: $0) }
            }
            body.append(contentsOf: "RIFF".utf8)
            write(UInt32(36 + pcm16.count))
            body.append(contentsOf: "WAVEfmt ".utf8)
            write(UInt32(16))
            write(UInt16(1))
            write(UInt16(1))
            write(UInt32(16000))
            write(UInt32(32000))
            write(UInt16(2))
            write(UInt16(16))
            body.append(contentsOf: "data".utf8)
            write(UInt32(pcm16.count))
            body.append(pcm16)
            body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
            var request = URLRequest(url: URL(string: "https://api.deepseek.com/v1/tools/asr")!)
            request.httpMethod = "POST"
            request.timeoutInterval = segmentStart == nil ? 5 : 18
            request.httpBody = body
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + credential.key, forHTTPHeaderField: "Authorization")
            guard authorized() else { throw Failure.changed }
            let data = try await perform(request)
            guard authorized() else { throw Failure.changed }
            struct Result: Decodable {
                let text: String
                let duration_ms: Double?
            }
            guard let result = try? JSONDecoder().decode(Result.self, from: data),
                  !result.text.contains(credential.key) else { throw Failure.invalidResponse }
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if segmentStart != nil {
                let expected = Double(pcm16.count) / 32
                guard let milliseconds = result.duration_ms, milliseconds > 0,
                      abs(milliseconds - expected) <= max(100, expected * 0.02),
                      text.contains(where: { $0.isLetter || $0.isNumber }) else { throw Failure.invalidResponse }
            }
            return text
        }

        private func request(_ credential: Credential, system: String, prompt: String, jsonObject: Bool) async throws -> String {
            let value = credential.config
            guard let url = URL(string: value.baseURL + "/chat/completions") else { throw Failure.endpoint }
            var body: [String: Any] = [
                "model": value.model, "stream": false,
                "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]
            ]
            switch value.provider {
            case .deepSeek: body["thinking"] = ["type": "disabled"]
            case .qwen: body["enable_thinking"] = false
            case .glm where value.model == value.provider.defaultModel: body["thinking"] = ["type": "disabled"]
            case .glm, .compatible: break
            }
            if jsonObject { body["response_format"] = ["type": "json_object"] }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + credential.key, forHTTPHeaderField: "Authorization")
            let data = try await perform(request)
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  root["error"] == nil, let first = (root["choices"] as? [[String: Any]])?.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String, !content.contains(credential.key)
            else { throw Failure.invalidResponse }
            if let reason = first["finish_reason"] as? String, reason != "stop" { throw Failure.interrupted }
            var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if jsonObject && text.hasPrefix("```") && text.hasSuffix("```") {
                text = text.components(separatedBy: .newlines).dropFirst().dropLast().joined(separator: "\n")
            }
            guard !text.isEmpty else { throw Failure.invalidResponse }
            return text
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard http.statusCode == 200 else { return (Data(), http) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw Failure.invalidResponse }
            data.append(byte)
        }
        return (data, http)
    }
}
