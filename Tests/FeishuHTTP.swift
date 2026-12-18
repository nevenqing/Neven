import Foundation

/// Synthetic responses only. No installed accounts, credentials or live network.
@MainActor
enum FeishuHTTPTests {
    private static let tokenPath = "/oauth/v3/token"
    private static let readPath = "/open-apis/im/v1/messages/mget"

    private static func fixture(_ status: Int, _ text: String,
                                check: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> FeishuHTTP {
        FeishuHTTP { request in
            check(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Location": "https://other.example/"])!
            return (Data(text.utf8), response)
        }
    }

    private static func expect(_ expected: FeishuHTTP.Failure,
                               _ operation: () async throws -> FeishuHTTP.JSON) async throws {
        do {
            _ = try await operation()
            preconditionFailure("Expected \(expected)")
        } catch let failure as FeishuHTTP.Failure {
            precondition(failure == expected && !failure.localizedDescription.contains("sensitive"))
        }
    }

    static func run() async throws {
        let authorization = fixture(400, #"{"error":"authorization_pending"}"#) { request in
            precondition(request.url?.absoluteString == "https://accounts.feishu.cn/oauth/v1/device_authorization")
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("a:b".utf8).base64EncodedString())
            precondition(String(decoding: request.httpBody!, as: UTF8.self) == "client_id=a&scope=a+b%2B%26%3D%25%E4%B8%AD")
        }
        let pending = try await authorization.form("/oauth/v1/device_authorization",
                                                   fields: ["scope": "a b+&=%中", "client_id": "a"], basic: "a:b")
        precondition(pending["error"] as? String == "authorization_pending")
        let denied = try await fixture(401, #"{"error":"invalid_client"}"#).form(tokenPath, fields: [:])
        precondition(denied["error"] as? String == "invalid_client")

        let messages = fixture(200, #"{"code":0,"data":{"count":2}}"#) { request in
            precondition(request.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/messages/mget?message_ids=one%2B1&message_ids=two%262")
            precondition(request.httpMethod == "GET" && request.httpBody == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        }
        let api = FeishuAPI(openID: "fixture") { method, path, query, body in
            try await messages.data(method, path, token: "fixture", query: query, body: body)
        }
        let result = try await api.request("GET", readPath, query: [.init(name: "message_ids", value: "one+1"),
                                                                  .init(name: "message_ids", value: "two&2")])
        precondition(result["count"] as? Int == 2 && result["code"] == nil)
        let search = fixture(200, #"{"code":0,"data":{}}"#) { request in
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let obj = try? JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
            precondition(obj?["query"] == "搜索")
        }
        _ = try await search.data("POST", "/open-apis/im/v1/messages/search", token: "fixture", body: ["query": "搜索"])

        let blocked = FeishuHTTP { _ in preconditionFailure("Invalid request reached transport") }
        for path in ["https://other.example/", "/open-apis/../oauth/", "/open-apis/%2e%2e/", "/open-apis/a?b=c"] {
            try await expect(.invalidRequest) { try await blocked.data("GET", path, token: "fixture") }
        }
        try await expect(.invalidRequest) { try await blocked.form("/open-apis/anything", fields: [:]) }
        try await expect(.invalidRequest) { try await blocked.data("POST", "/open-apis/im/v1/messages", token: "fixture") }
        try await expect(.invalidToken) { try await blocked.data("GET", readPath, token: "bad\r\nX: injected") }

        for (status, expected) in [(302, FeishuHTTP.Failure.redirected), (429, .rateLimited), (503, .http(503))] {
            let client = fixture(status, #"{"code":0,"data":{},"msg":"sensitive"}"#)
            try await expect(expected) { try await client.form(tokenPath, fields: [:]) }
            try await expect(expected) { try await client.data("GET", readPath, token: "fixture") }
        }
        for (status, raw, expected) in [
            (401, "sensitive", FeishuHTTP.Failure.invalidToken), (403, "sensitive", .forbidden),
            (400, #"{"code":99991668}"#, .invalidToken), (200, #"{"code":99991677}"#, .invalidToken),
            (200, #"{"code":99991672}"#, .forbidden), (400, #"{"code":230027}"#, .forbidden),
            (400, #"{"code":230001,"msg":"sensitive"}"#, .api(230001)),
            (200, #"{"code":false,"data":{}}"#, .invalidResponse), (200, #"{"code":0}"#, .invalidResponse),
            (200, "sensitive", .invalidResponse)
        ] {
            try await expect(expected) { try await fixture(status, raw).data("GET", readPath, token: "fixture") }
        }
        try await expect(.invalidResponse) { try await fixture(400, "sensitive").form(tokenPath, fields: [:]) }
        let disconnected = FeishuHTTP { _ in throw NSError(domain: "sensitive", code: 1) }
        try await expect(.network) { try await disconnected.form(tokenPath, fields: [:]) }
        let cancelled = FeishuHTTP { _ in throw URLError(.cancelled) }
        do {
            _ = try await cancelled.form(tokenPath, fields: [:])
            preconditionFailure("Cancellation lost")
        } catch is CancellationError {}
        #if NEVEN_STANDALONE
        try await expect(.disabled) { try await FeishuHTTP().form(tokenPath, fields: [:]) }
        #endif
        print("PASS Feishu HTTP form, read-only requests, OAuth polling, redirection, cancellation and safe errors")
    }
}
