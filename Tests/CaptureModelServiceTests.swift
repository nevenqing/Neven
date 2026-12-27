import Foundation

private extension CaptureModelService.Client {
    @discardableResult
    func verifyAndSave(_ config: CaptureModelConfig, apiKey: String) async throws -> CaptureModelConfig {
        try await save(verify(config, apiKey: apiKey))
    }
}

/// In-memory credentials and an injected transport. No Keychain access or real HTTP.
@main enum CaptureModelServiceTests {
    typealias Issue = CaptureModelService.Failure
    typealias Client = CaptureModelService.Client

    private final class Memory: @unchecked Sendable {
        let lock = NSLock()
        var stored: [CaptureModelProvider: Data] = [:]
        var reads = 0
        var grantOnPrompt = false
        var rejectSilent = false
        var deny = false
        var vault: CaptureModelService.Vault {
            .init(read: { provider in try self.lock.withLock {
                self.reads += 1
                if self.deny || (self.rejectSilent && CaptureModelService.unattended) { throw Issue.storage }
                if self.grantOnPrompt && !CaptureModelService.unattended { self.rejectSilent = false }
                return self.stored[provider]
            } },
                  write: { provider, data in self.lock.withLock { self.stored[provider] = data } })
        }
    }

    private static func expect(_ issue: Issue, _ body: () async throws -> Void) async throws {
        do {
            try await body()
            preconditionFailure("Unexpected success")
        } catch let actual as Issue {
            precondition(actual == issue && !actual.localizedDescription.contains("private"))
        }
    }

    private static func fixture(_ request: URLRequest, status: Int = 200,
                                answer: String = #"{"ok":true}"#, finish: String = "stop") throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [["finish_reason": finish, "message": ["role": "assistant", "content": answer]]]
        ])
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Location": "https://other.example/"])!
        return (data, response)
    }

    private static func checkResume() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = Memory()
        let setup = Client(vault: memory.vault, suite: suite) { try fixture($0) }
        let initial = try await setup.verifyAndSave(.init(provider: .deepSeek), apiKey: UUID().uuidString)
        let offline = Client(vault: memory.vault, suite: suite) { _ in fatalError("Unexpected network request") }
        CaptureModelPreferences.select(initial, in: defaults)
        defaults.set(true, forKey: CaptureModelPreferences.speechKey)
        CaptureModelPreferences.select(nil, in: defaults)
        try await expect(.changed) { _ = try await offline.resumeSaved(.init(provider: .deepSeek)) }
        let next = try await offline.resumeSaved(initial)
        precondition(next.approvalID != initial.approvalID && next.model == initial.model)
        CaptureModelPreferences.select(next, in: defaults)
        precondition(CaptureModelPreferences.activeConfig(in: defaults) == next)
        precondition(!defaults.bool(forKey: CaptureModelPreferences.speechKey))
        try await expect(.changed) { _ = try await offline.resumeSaved(initial) }
        CaptureModelPreferences.select(nil, in: defaults)
        try memory.vault.write(.deepSeek, nil)
        try await expect(.key) { _ = try await offline.resumeSaved(next) }
        precondition(CaptureModelPreferences.activeConfig(in: defaults) == nil)
        print("PASS offline saved connection, stale approval, missing key and automatic consent isolation")
    }

    static func checkPreview() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = Memory()
        let secret = UUID().uuidString
        let setup = Client(vault: memory.vault, suite: suite) { try fixture($0) }
        let config = try await setup.verifyAndSave(.init(provider: .deepSeek), apiKey: secret)
        CaptureModelPreferences.select(config, in: defaults)
        let offline = Client(vault: memory.vault, suite: suite) { _ in fatalError("audio without permission") }
        let audio = Data(repeating: 123, count: 44800)
        try await expect(.changed) { _ = try await offline.transcribePreview(config, pcm16: audio) }
        defaults.set(config.approvalID!.uuidString, forKey: CaptureModelPreferences.liveSpeechApprovalKey)
        let api = Client(vault: memory.vault, suite: suite) { request in
            precondition(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret)
            let body = request.httpBody!
            let start = body.range(of: Data("RIFF".utf8))!.lowerBound
            precondition(body[start+24..<start+28].elementsEqual([128,62,0,0]))
            precondition(body[start+34..<start+36].elementsEqual([16,0]))
            precondition(body[start+44..<start+44+audio.count] == audio)
            return (Data(#"{"text":"蓝色气球"}"#.utf8), try fixture(request).1)
        }
        let words = try await api.transcribePreview(config, pcm16: audio)
        precondition(words == "蓝色气球")
        try await expect(.invalidResponse) { _ = try await offline.transcribePreview(config, pcm16: Data(count: 256002)) }
        let start = Date()
        let segment = Data(repeating: 56, count: 75 * 32000)
        try await expect(.changed) { _ = try await offline.transcribeSegment(config, pcm16: segment, startedAt: start) }
        CaptureModelPreferences.enableDaySpeech(for: config, now: start, in: defaults)
        try await expect(.changed) { _ = try await offline.transcribeSegment(config, pcm16: segment, startedAt: start.addingTimeInterval(-1)) }
        try await expect(.invalidResponse) { _ = try await offline.transcribeSegment(config, pcm16: Data(count: 120 * 32000 + 2), startedAt: start) }
        let archive = Client(vault: memory.vault, suite: suite) { request in
            precondition(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
            precondition(request.httpBody!.count > segment.count)
            return (Data(#"{"text":"完整的转写。","duration_ms":75000}"#.utf8), try fixture(request).1)
        }
        let result = try await archive.transcribeSegment(config, pcm16: segment, startedAt: start)
        precondition(result == "完整的转写。")
        let partial = Client(vault: memory.vault, suite: suite) { request in
            (Data(#"{"text":"丢失了大部分","duration_ms":1000}"#.utf8), try fixture(request).1)
        }
        try await expect(.invalidResponse) { _ = try await partial.transcribeSegment(config, pcm16: segment, startedAt: start) }
        CaptureModelPreferences.select(nil, in: defaults)
        CaptureModelPreferences.select(config, in: defaults)
        try await expect(.changed) { _ = try await offline.transcribePreview(config, pcm16: audio) }
        try await expect(.changed) { _ = try await offline.transcribeSegment(config, pcm16: segment, startedAt: start) }
        print("PASS ASR consent isolation, bounded mono PCM16 WAV, response and revocation")
    }

    static func main() async throws {
        try await checkPreview()
        try await checkSession()
        try await checkResume()
        let suite = "Neven.CaptureModelTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = Memory()
        let secret = UUID().uuidString
        let customSecret = UUID().uuidString
        let deepSeek = CaptureModelConfig(provider: .deepSeek)
        let client = Client(vault: memory.vault, suite: suite) { request in
            precondition(request.url?.absoluteString == "https://api.deepseek.com/chat/completions")
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret)
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains(secret))
            precondition(body["model"] as? String == "deepseek-flash")
            precondition((body["thinking"] as? [String:String])?["type"] == "disabled")
            precondition((body["response_format"] as? [String:String])?["type"] == "json_object")
            let messages = body["messages"] as! [[String:String]]
            precondition(messages.compactMap { $0["role"] } == ["system", "user"])
            if messages.last?["content"] == "测试材料" {
                return try fixture(request, answer: #"{"title":"示例"}"#)
            }
            return try fixture(request)
        }

        try await expect(.key) { try await client.verifyAndSave(deepSeek, apiKey: "") }
        try await expect(.key) { try await client.verifyAndSave(deepSeek, apiKey: secret + "\r\nX:1") }
        try await expect(.endpoint) {
            try await client.verifyAndSave(.init(provider: .deepSeek, baseURL: "https://other.example"), apiKey: secret)
        }
        let verification = try await client.verify(deepSeek, apiKey: secret)
        precondition(CaptureModelService.config(for: .deepSeek, defaults: defaults) == nil)
        let tested = try memory.vault.read(.deepSeek)
        precondition(tested == nil)
        let first = try await client.save(verification)
        try await expect(.changed) { try await client.save(verification) }
        let active = try await client.verifyAndSave(deepSeek, apiKey: "")
        precondition(active.approvalID != nil && first.approvalID != active.approvalID)
        precondition(CaptureModelService.config(for: .deepSeek, defaults: defaults) == active)
        let (metadataKey, raw) = defaults.persistentDomain(forName: suite)!.first!
        let data = raw as! Data
        precondition(!String(decoding: data, as: UTF8.self).contains(secret))
        typealias Preferences = CaptureModelPreferences
        Preferences.select(active, in: defaults)
        try await expect(.changed) {
            _ = try await client.complete(active, system: "", prompt: "已撤销权限", jsonObject: true,
                                          stillAuthorized: { false })
        }
        let answer = try await client.complete(active, system: "给出 JSON", prompt: "测试材料", jsonObject: true)
        precondition(answer == #"{"title":"示例"}"#)
        try await expect(.changed) {
            _ = try await client.complete(first, system: "", prompt: "", jsonObject: false)
        }
        print("PASS verified requests, safe metadata, exact endpoint and credential reuse")

        Preferences.select(nil, in: defaults)
        try await expect(.changed) {
            _ = try await client.complete(active, system: "", prompt: "", jsonObject: false)
        }
        defaults.set(CaptureModelProvider.deepSeek.rawValue, forKey: Preferences.providerKey)
        defaults.set(try JSONEncoder().encode(deepSeek), forKey: metadataKey)
        let legacy = Preferences.activeConfig(in: defaults)
        precondition(legacy == deepSeek && legacy?.approvalID == nil)
        defaults.set(data, forKey: metadataKey)
        precondition(Preferences.activeConfig(in: defaults) == nil)
        Preferences.select(first, in: defaults)
        precondition(Preferences.activeConfig(in: defaults) == nil)
        Preferences.select(active, in: defaults)
        precondition(Preferences.activeConfig(in: defaults) == active)
        defaults.set(true, forKey: Preferences.speechKey)
        defaults.set(true, forKey: Preferences.titleKey)
        Preferences.select(nil, in: defaults)
        precondition(Preferences.activeConfig(in: defaults) == nil)
        precondition(defaults.string(forKey: Preferences.approvalIDKey) == nil)
        precondition(!defaults.bool(forKey: Preferences.speechKey) && !defaults.bool(forKey: Preferences.titleKey))
        precondition(CaptureModelService.config(for: .deepSeek, defaults: defaults) == active)
        print("PASS legacy scope, explicit approval, stale grants and return to local")

        let presets: [(CaptureModelProvider, String, String)] = [
            (.qwen, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen-plus"),
            (.glm, "https://open.bigmodel.cn/api/paas/v4/chat/completions", "glm-4.7-flash")
        ]
        for (provider, endpoint, model) in presets {
            let preset = Client(vault: memory.vault, suite: suite) { request in
                precondition(request.url?.absoluteString == endpoint)
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                precondition(body["model"] as? String == model)
                precondition((body["response_format"] as? [String:String])?["type"] == "json_object")
                if provider == .qwen {
                    precondition(body["enable_thinking"] as? Bool == false && body["thinking"] == nil)
                } else {
                    precondition((body["thinking"] as? [String:String])?["type"] == "disabled")
                }
                return try fixture(request)
            }
            try await expect(.endpoint) {
                _ = try await preset.verify(.init(provider: provider, baseURL: "https://other.example"), apiKey: secret)
            }
            let result = try await preset.verify(.init(provider: provider), apiKey: secret)
            try await preset.remove(provider)
            try await expect(.changed) { try await preset.save(result) }
        }
        print("PASS pinned Qwen and GLM endpoints, JSON mode and remove-after-test")

        let custom = Client(vault: memory.vault, suite: suite) { request in
            precondition(request.url?.absoluteString == "https://test.example/v1/chat/completions")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + customSecret)
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["thinking"] == nil)
            return try fixture(request, answer: "```json\n{\"ok\":true}\n```")
        }
        let input = CaptureModelConfig(provider: .compatible, baseURL: " https://test.example/v1/chat/completions/", model: "custom")
        let customConnection = try await custom.verifyAndSave(input, apiKey: customSecret)
        let normalized = try await custom.verifyAndSave(customConnection, apiKey: "")
        precondition(normalized.baseURL == "https://test.example/v1")
        for bad in ["http://example.com", "https://u:p@example.com", "https://host/v1?key=x", "https://host#fragment",
                    "https://host/../other", "https://host/%2e%2e", "https://host\\@evil.example", ""] {
            try await expect(.endpoint) {
                try await custom.verifyAndSave(.init(provider: .compatible, baseURL: bad, model: "custom"), apiKey: customSecret)
            }
        }
        var changed = normalized
        changed.baseURL = "https://other.example/v1"
        try await expect(.key) { try await custom.verifyAndSave(changed, apiKey: "") }
        try await expect(.changed) {
            _ = try await custom.complete(changed, system: "", prompt: "", jsonObject: false)
        }
        print("PASS custom endpoint normalization, rejected cross-endpoint and stale configurations")

        let failures: [(Int, Issue)] = [(302, .redirect), (307, .redirect), (401, .authorization), (402, .balance),
                                        (403, .authorization), (404, .model), (429, .limited), (500, .unavailable), (200, .invalidResponse)]
        for (status, issue) in failures {
            let broken = Client(vault: memory.vault, suite: suite) { try fixture($0, status: status, answer: "private") }
            try await expect(issue) { try await broken.verifyAndSave(deepSeek, apiKey: UUID().uuidString) }
        }
        let slow = Client(vault: memory.vault, suite: suite) { _ in throw URLError(.timedOut) }
        try await expect(.timeout) { try await slow.verifyAndSave(deepSeek, apiKey: UUID().uuidString) }
        let cut = Client(vault: memory.vault, suite: suite) { try fixture($0, finish: "length") }
        try await expect(.interrupted) { try await cut.verifyAndSave(deepSeek, apiKey: UUID().uuidString) }
        try await client.verifyAndSave(deepSeek, apiKey: "")
        try await client.remove(.deepSeek)
        precondition(CaptureModelService.config(for: .deepSeek, defaults: defaults) == nil)
        precondition(CaptureModelService.config(for: .compatible, defaults: defaults) == normalized)
        let removed = try memory.vault.read(.deepSeek)
        precondition(removed == nil)
        print("PASS error redaction, failed update preserves old login, provider-specific removal")

        let (started, signal) = AsyncStream.makeStream(of: Bool.self)
        let (response, resume) = AsyncStream.makeStream(of: Bool.self)
        let delayed = Client(vault: memory.vault, suite: suite) { request in
            signal.yield(true)
            for await _ in response { break }
            return try fixture(request)
        }
        let pending = Task { try await delayed.verifyAndSave(normalized, apiKey: customSecret) }
        for await _ in started { break }
        try await delayed.remove(.compatible)
        resume.yield(true)
        try await expect(.changed) { _ = try await pending.value }
        precondition(CaptureModelService.config(for: .compatible, defaults: defaults) == nil)
        print("PASS late verification cannot resurrect removed credentials")
    }

    static func checkSession() async throws {
        let suite = "Neven.Keychain." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = Memory()
        let client = Client(vault: vault.vault, suite: suite) { request in
            try fixture(request, status: request.httpBody.map { String(decoding: $0, as: UTF8.self).contains("拒绝") } == true ? 401 : 200)
        }
        let initial = try await client.verifyAndSave(.init(provider: .deepSeek), apiKey: UUID().uuidString)
        CaptureModelPreferences.select(initial, in: defaults)
        vault.rejectSilent = true
        let background = await CaptureModelService.$unattended.withValue(true) {
            await client.prepareForAutomation(initial)
        }
        precondition(!background && vault.reads == 1)
        vault.grantOnPrompt = true
        let ready = await client.prepareForAutomation(initial)
        // The foreground host first tries silently, prompts once and proves
        // independent access by bypassing its cache for the last read.
        precondition(ready && vault.reads == 4 && !vault.rejectSilent)
        let warmCount = vault.reads
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for _ in 0..<12 {
                tasks.addTask {
                    _ = try await client.complete(initial, system: "", prompt: "普通请求", jsonObject: true)
                }
            }
            try await tasks.waitForAll()
        }
        precondition(vault.reads == warmCount)
        try await expect(.authorization) {
            _ = try await client.complete(initial, system: "", prompt: "拒绝", jsonObject: true)
        }
        vault.deny = true
        try await expect(.storage) {
            _ = try await client.complete(initial, system: "", prompt: "", jsonObject: true)
        }
        precondition(vault.reads == warmCount + 1)
        vault.deny = false
        _ = try await client.complete(initial, system: "", prompt: "", jsonObject: true)
        let changed = try await client.verifyAndSave(initial, apiKey: UUID().uuidString)
        CaptureModelPreferences.select(changed, in: defaults)
        _ = try await client.complete(changed, system: "", prompt: "", jsonObject: true)
        precondition(vault.reads == warmCount + 3)
        try await expect(.changed) {
            _ = try await client.complete(initial, system: "", prompt: "", jsonObject: true)
        }
        try await client.remove(.deepSeek)
        try await expect(.changed) {
            _ = try await client.complete(changed, system: "", prompt: "", jsonObject: true)
        }
        print("PASS silent failure, foreground warm-up, 12 shared requests, invalidation after 401, rotation and removal")
    }
}
