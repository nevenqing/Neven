import Foundation

/// In-memory credentials and an injected transport. No Keychain access or real HTTP.
@main enum CaptureModelServiceTests {
    typealias Issue = CaptureModelService.Failure
    typealias Client = CaptureModelService.Client

    private final class Memory: @unchecked Sendable {
        let lock = NSLock()
        var stored: [CaptureModelProvider: Data] = [:]
        var vault: CaptureModelService.Vault {
            .init(read: { provider in self.lock.withLock { self.stored[provider] } },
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

    static func main() async throws {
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
        try await client.verifyAndSave(deepSeek, apiKey: secret)
        try await client.verifyAndSave(deepSeek, apiKey: "")
        precondition(CaptureModelService.config(for: .deepSeek, defaults: defaults) == deepSeek)
        let data = defaults.persistentDomain(forName: suite)!.values.first as! Data
        precondition(!String(decoding: data, as: UTF8.self).contains(secret))
        let answer = try await client.complete(deepSeek, system: "给出 JSON", prompt: "测试材料", jsonObject: true)
        precondition(answer == #"{"title":"示例"}"#)
        print("PASS verified requests, safe metadata, exact endpoint and credential reuse")

        let custom = Client(vault: memory.vault, suite: suite) { request in
            precondition(request.url?.absoluteString == "https://test.example/v1/chat/completions")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + customSecret)
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["thinking"] == nil)
            return try fixture(request, answer: "```json\n{\"ok\":true}\n```")
        }
        let input = CaptureModelConfig(provider: .compatible, baseURL: " https://test.example/v1/chat/completions/", model: "custom")
        let normalized = try await custom.verifyAndSave(input, apiKey: customSecret)
        precondition(normalized.baseURL == "https://test.example/v1")
        try await custom.verifyAndSave(normalized, apiKey: "")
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
}
