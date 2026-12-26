import Foundation
import zlib

/// Every installation owns its own Feishu client. A registration grant is
/// distinct from the user's consent to read data in the background.
struct FeishuOAuth {
    typealias JSON = [String: Any]
    struct Client: Codable, Equatable {
        let id: String
        let secret: String
        let owner: String?
        let scopes: [String]
    }
    struct Token: Codable {
        let access: String
        let refresh: String
        let expires: Date
        let renewBefore: Date?
    }
    struct Grant: Codable {
        let client: Client
        let openID: String
        let token: Token
    }
    struct Challenge {
        let url: URL
        let code: String?
        let registering: Bool
    }

    enum Failure: LocalizedError {
        case malformed, denied, expired, authorization, differentUser, unsupported, insufficient, missing, storage, unavailable
        var errorDescription: String? {
            switch self {
            case .malformed: "飞书没有返回可用的授权信息，请重试。"
            case .denied: "飞书未同意连接。可重试，或联系组织管理员开通。"
            case .expired: "本次连接已超时，请重新连接。"
            case .authorization: "飞书授权已失效，请在「连接与设置 → 自动日记」重新授权。"
            case .differentUser: "两次确认的账号不同，请用创建应用的飞书账号重新授权。"
            case .unsupported: "目前仅支持飞书中国版账号。"
            case .insufficient: "缺少飞书读取或离线访问权限，请确认组织已允许这些权限并重新授权。"
            case .missing: "请先在「连接与设置 → 自动日记」连接飞书。"
            case .storage: "无法访问本机钥匙串，请解锁后重试。"
            case .unavailable: "飞书暂时无法完成授权，请稍后再试。"
            }
        }
    }

    static let registration = "/oauth/v1/app/registration"
    static let device = "/oauth/v1/device_authorization"
    static let token = "/oauth/v3/token"
    static func scopes(document: Bool) -> [String] {
        var permissions = ["offline_access", "search:message", "im:message:readonly", "im:message.p2p_msg:get_as_user",
                           "im:message.group_msg:get_as_user", "calendar:calendar.event:read", "calendar:calendar:read"]
        if document {
            permissions += ["docx:document:readonly", "wiki:node:read", "vc:meeting.meetingevent:read"]
        }
        return permissions
    }

    let http: FeishuHTTP
    var now: () -> Date = { Date() }
    var wait: (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// Feishu's SDK uses Base64URL(GZIP(JSON)) for a minimal scope template.
    static func template(scopes: [String]) throws -> String {
        let payload = try JSONSerialization.data(withJSONObject: [
            "preset": false, "scopes": ["user": scopes]
        ], options: .sortedKeys)
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8,
                            Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.malformed }
        defer { deflateEnd(&stream) }
        var bytes = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(payload.count))))
        let result = payload.withUnsafeBytes { raw in
            bytes.withUnsafeMutableBufferPointer { dest -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(raw.count)
                stream.next_out = dest.baseAddress
                stream.avail_out = uInt(dest.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END else { throw Failure.malformed }
        return Data(bytes.prefix(Int(stream.total_out))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func challenge(_ value: JSON, scopes: [String]?, existing: Client?) throws -> Challenge {
        let complete = value["verification_uri_complete"] as? String
        let userCode = value["user_code"] as? String
        guard let address = complete ?? value["verification_uri"] as? String,
              var url = URLComponents(string: address), url.scheme == "https",
              ["accounts.feishu.cn", "open.feishu.cn", "passport.feishu.cn"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              complete != nil || userCode?.isEmpty == false else { throw Failure.malformed }
        if let scopes {
            var query = url.queryItems ?? []
            let settings = ["from": "sdk", "tp": "sdk", "source": "Neven",
                            "name": "NowDot 日记", "desc": "在这台 Mac 汇总本人参与的沟通和日程，生成个人日记。",
                            "addons": try Self.template(scopes: scopes)]
            query.removeAll { settings[$0.name] != nil || ["clientID", "createOnly"].contains($0.name) }
            for key in settings.keys.sorted() { query.append(.init(name: key, value: settings[key])) }
            if let existing {
                query.append(.init(name: "clientID", value: existing.id))
            } else {
                query.append(.init(name: "createOnly", value: "true"))
            }
            url.queryItems = query
        }
        guard let verified = url.url else { throw Failure.malformed }
        return Challenge(url: verified, code: complete == nil ? userCode : nil, registering: scopes != nil)
    }

    private func poll(_ begin: JSON, parameters: [String: String], at path: String,
                      show: (Challenge) throws -> Void, scopes: [String]? = nil, existing: Client? = nil) async throws -> JSON {
        try checkError(begin)
        guard let code = begin["device_code"] as? String, !code.isEmpty else { throw Failure.malformed }
        let ttl = (begin["expires_in"] ?? begin["expire_in"]) as? Int ?? 240
        let expires = now().addingTimeInterval(TimeInterval(min(ttl, 3600)))
        var interval = max(1, begin["interval"] as? Int ?? 5)
        var fields = parameters
        fields["device_code"] = code
        try Task.checkCancellation()
        try show(challenge(begin, scopes: scopes, existing: existing))
        while now() < expires {
            try await wait(interval)
            try Task.checkCancellation()
            guard now() < expires else { break }
            let response = try await http.form(path, fields: fields)
            switch response["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            default:
                try checkError(response)
                return response
            }
        }
        throw Failure.expired
    }

    private func checkError(_ json: JSON) throws {
        let code = json["code"] as? Int ?? 0
        switch json["error"] as? String {
        case "access_denied": throw Failure.denied
        case "expired_token": throw Failure.expired
        case "invalid_grant", "invalid_client": throw Failure.authorization
        case "invalid_scope", "insufficient_scope": throw Failure.insufficient
        case nil where code == 0: return
        default: throw [20024, 20026, 20037].contains(code) ? Failure.authorization : Failure.unavailable
        }
    }

    func register(scopes: [String], existing: Client?, show: (Challenge) throws -> Void) async throws -> Client {
        let begin = try await http.form(Self.registration, fields: [
            "action": "begin", "archetype": "PersonalAgent", "auth_method": "client_secret", "request_user_info": "open_id"
        ])
        let result = try await poll(begin, parameters: ["action": "poll"], at: Self.registration,
                                    show: show, scopes: scopes, existing: existing)
        guard let id = result["client_id"] as? String, id.hasPrefix("cli_"),
              let secret = result["client_secret"] as? String, !secret.isEmpty else { throw Failure.malformed }
        let info = result["user_info"] as? JSON
        guard (info?["tenant_brand"] as? String) != "lark" else { throw Failure.unsupported }
        let owner = info?["open_id"] as? String
        if let existing {
            guard id == existing.id, owner == nil || existing.owner == nil || owner == existing.owner
            else { throw Failure.differentUser }
        }
        return Client(id: id, secret: secret, owner: owner ?? existing?.owner, scopes: scopes)
    }

    func authorize(_ client: Client, show: (Challenge) throws -> Void) async throws -> Grant {
        let begin = try await http.form(Self.device, fields: [
            "client_id": client.id, "scope": client.scopes.joined(separator: " ")
        ], basic: client.id + ":" + client.secret)
        let json = try await poll(begin, parameters: [
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "client_id": client.id, "client_secret": client.secret
        ], at: Self.token, show: show)
        let token = try parse(json, scopes: client.scopes)
        let info = try await http.data("GET", "/open-apis/authen/v1/user_info", token: token.access)
        guard let id = info["open_id"] as? String, id.hasPrefix("ou_") else { throw Failure.malformed }
        guard client.owner == nil || client.owner == id else { throw Failure.differentUser }
        return Grant(client: client, openID: id, token: token)
    }

    func renew(_ grant: Grant) async throws -> Grant {
        if let limit = grant.token.renewBefore, limit <= now() { throw Failure.authorization }
        let json = try await http.form(Self.token, fields: [
            "grant_type": "refresh_token", "client_id": grant.client.id,
            "client_secret": grant.client.secret, "refresh_token": grant.token.refresh
        ])
        try checkError(json)
        return Grant(client: grant.client, openID: grant.openID, token: try parse(json, scopes: grant.client.scopes))
    }

    private func parse(_ json: JSON, scopes: [String]) throws -> Token {
        guard let access = json["access_token"] as? String, !access.isEmpty,
              let refresh = json["refresh_token"] as? String, !refresh.isEmpty,
              let seconds = json["expires_in"] as? Int, seconds > 0,
              ((json["token_type"] as? String) ?? "bearer").lowercased() == "bearer"
        else { throw Failure.insufficient }
        if let granted = json["scope"] as? String {
            let permissions = Set(granted.split { $0.isWhitespace || $0 == "," }.map(String.init))
            guard Set(scopes).subtracting(["offline_access"]).isSubset(of: permissions) else { throw Failure.insufficient }
        }
        // Missing lifetime is not an expiry signal. Let the issuer decide
        // instead of imposing a local seven-day cutoff.
        let issued = now()
        let lifetime = json["refresh_token_expires_in"] as? Int
        return Token(access: access, refresh: refresh, expires: issued.addingTimeInterval(TimeInterval(seconds)),
                     renewBefore: lifetime.map { issued.addingTimeInterval(TimeInterval($0)) })
    }
}
