import Foundation

struct FeishuAPI: Sendable {
    let openID: String
    let send: @Sendable (String, String, [URLQueryItem], [String: Any]?) async throws -> [String: Any]

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [],
                 body: [String: Any]? = nil) async throws -> [String: Any] {
        try await send(method, path, query, body)
    }
}

/// Only public Feishu endpoints. Credentials are confined to headers and form bodies.
struct FeishuHTTP: Sendable {
    typealias JSON = [String: Any]
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    enum Failure: LocalizedError, Equatable {
        case disabled, invalidRequest, invalidToken, forbidden, redirected
        case network, timedOut, rateLimited, invalidResponse, http(Int), api(Int)

        var errorDescription: String? {
            switch self {
            case .disabled: "此版本未启用飞书连接。"
            case .invalidRequest: "飞书请求参数无效。"
            case .invalidToken: "飞书授权已失效，请重新连接。"
            case .forbidden: "飞书权限不足，请检查应用权限、个人授权和内容可见范围。"
            case .redirected: "飞书接口返回了重定向，已停止请求。"
            case .network: "无法连接飞书，请检查网络后重试。"
            case .timedOut: "连接飞书超时，请稍后重试。"
            case .rateLimited: "飞书请求过于频繁，请稍后重试。"
            case .invalidResponse: "飞书返回的数据格式异常，请稍后重试。"
            case .http(let status) where status >= 500: "飞书服务暂时不可用（HTTP \(status)），请稍后重试。"
            case .http(let status): "飞书请求失败（HTTP \(status)）。"
            case .api(let code): "飞书接口返回错误（错误码 \(code)）。"
            }
        }
    }

    private let transport: Transport

    init(transport: @escaping Transport = { try await FeishuHTTP.fetch($0) }) {
        self.transport = transport
    }

    func form(_ path: String, fields: [String: String], basic: String? = nil) async throws -> JSON {
        guard ["/oauth/v1/app/registration", "/oauth/v1/device_authorization", "/oauth/v3/token",
               "/oauth/v1/revoke"].contains(path),
              let url = URL(string: "https://accounts.feishu.cn" + path) else { throw Failure.invalidRequest }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let basic {
            request.setValue("Basic " + Data(basic.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")
        func encode(_ value: String) throws -> String {
            guard let value = value.addingPercentEncoding(withAllowedCharacters: safe) else { throw Failure.invalidRequest }
            return value.replacingOccurrences(of: "%20", with: "+")
        }
        let pairs = try fields.sorted { $0.key < $1.key }.map { try encode($0.key) + "=" + encode($0.value) }
        request.httpBody = Data(pairs.joined(separator: "&").utf8)
        // A 400 may be the normal authorization_pending or slow_down response.
        return try await response(request, oauth: true)
    }

    func data(_ method: String, _ path: String, token: String, query: [URLQueryItem] = [],
              body: JSON? = nil) async throws -> JSON {
        // Search is the only API read that needs POST. Never forward a URL supplied by a message.
        guard (method == "GET" && body == nil) || (method == "POST" && path == "/open-apis/im/v1/messages/search"),
              path.hasPrefix("/open-apis/"), !path.contains("//"), !path.contains(".."),
              path.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                     (97...122).contains($0) || [45, 46, 47, 95].contains($0) || ($0 == 64 && path.hasPrefix("/open-apis/calendar/v4/calendars/")) }) else {
            throw Failure.invalidRequest
        }
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalidToken }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "open.feishu.cn"
        parts.path = path
        if !query.isEmpty {
            parts.queryItems = query
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw Failure.invalidRequest }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            guard JSONSerialization.isValidJSONObject(body),
                  let bytes = try? JSONSerialization.data(withJSONObject: body) else { throw Failure.invalidRequest }
            request.httpBody = bytes
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await response(request, oauth: false)
    }

    private func response(_ request: URLRequest, oauth: Bool) async throws -> JSON {
        try Task.checkCancellation()
        let bytes: Data, http: HTTPURLResponse
        do { (bytes, http) = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch {
            // URLError may include a private URL or query. Never forward the underlying description.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw Failure.timedOut }
            throw Failure.network
        }
        try Task.checkCancellation()
        let status = http.statusCode
        switch status {
        case 300..<400: throw Failure.redirected
        case 401 where !oauth: throw Failure.invalidToken
        case 403 where !oauth: throw Failure.forbidden
        case 429: throw Failure.rateLimited
        case 200..<500: break
        default: throw Failure.http(status)
        }
        guard bytes.count <= (oauth ? 1 : 32) * 1_024 * 1_024,
              let json = try? JSONSerialization.jsonObject(with: bytes) as? JSON else { throw Failure.invalidResponse }
        if oauth { return json }
        guard let number = json["code"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(), let code = number as? Int else {
            throw Failure.invalidResponse
        }
        switch code {
        case 0: break
        case 99991661, 99991663, 99991668, 99991671, 99991677: throw Failure.invalidToken
        case 99991672, 99991676, 99991679, 230027, 230073, 121005: throw Failure.forbidden
        case 99991400: throw Failure.rateLimited
        default: throw Failure.api(code)
        }
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        guard let data = json["data"] as? JSON else { throw Failure.invalidResponse }
        return data
    }

    #if !NEVEN_STANDALONE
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
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    #endif

    private static func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        #if NEVEN_STANDALONE
        throw Failure.disabled
        #else
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        return (bytes, http)
        #endif
    }
}
