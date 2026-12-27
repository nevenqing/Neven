import Foundation
import zlib

@MainActor
enum FeishuConnectionTests {
    private actor FakeServer {
        var denied = false
        var spoof = false
        var mismatch = false
        var revoked = false
        var rejectOnce = false
        var rotations = 0
        var polls = 0
        var registrations = 0
        var offline = false
        func offline(_ value: Bool) { offline = value }
        func set(denied: Bool = false, spoof: Bool = false, mismatch: Bool = false,
                 revoked: Bool = false, rejectOnce: Bool = false) {
            self.denied = denied
            self.spoof = spoof
            self.mismatch = mismatch
            self.revoked = revoked
            self.rejectOnce = rejectOnce
        }
        func respond(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            func reply(_ body: [String: Any], status: Int = 200) throws -> (Data, HTTPURLResponse) {
                (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: url, statusCode: status,
                    httpVersion: nil, headerFields: nil)!)
            }
            switch url.path {
            case FeishuOAuth.registration:
                if form.contains("action=begin") {
                    registrations += 1
                    let host = spoof ? "open.feishu.cn.evil.invalid" : "open.feishu.cn"
                    return try reply(["device_code": "challenge", "interval": 1,
                                      "verification_uri_complete": "https://\(host)/page/launcher?user_code=one"])
                }
                precondition(form.contains("action=poll"))
                return try reply(["client_id": "cli_sample", "client_secret": String("abc".reversed()),
                                  "user_info": ["open_id": "ou_test"]])
            case FeishuOAuth.device:
                precondition(form.contains("offline_access") && form.contains("search%3Amessage"))
                precondition(!form.contains("docx") && !form.contains("send_as_bot"))
                precondition(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
                return try reply(["device_code": "consent", "interval": 1,
                                  "verification_uri_complete": "https://accounts.feishu.cn/authorize?code=m"])
            case FeishuOAuth.token:
                if offline { throw URLError(.notConnectedToInternet) }
                if form.contains("grant_type=refresh_token") {
                    if revoked { return try reply(["error": "invalid_grant"], status: 400) }
                    precondition(form.contains("refresh_token=refresh\(rotations)"))
                    rotations += 1
                    try await Task.sleep(for: .milliseconds(30))
                } else {
                    precondition(form.contains("device_code=consent"))
                    if denied { return try reply(["error": "access_denied"], status: 400) }
                    polls += 1
                    if polls < 3 { return try reply(["error": polls == 1 ? "authorization_pending" : "slow_down"], status: 400) }
                }
                return try reply(["access_token": "access\(rotations)", "refresh_token": "refresh\(rotations)",
                                  "expires_in": 7200, "refresh_token_expires_in": 604800])
            case "/open-apis/authen/v1/user_info":
                return try reply(["code": 0, "data": ["open_id": mismatch ? "ou_other" : "ou_test"]])
            case "/open-apis/im/v1/messages/mget":
                if rejectOnce { rejectOnce = false; return try reply(["code": 99991677], status: 401) }
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer access\(rotations)")
                return try reply(["code": 0, "data": ["items": []]])
            default: preconditionFailure("Unexpected request")
            }
        }
    }

    private static func originalConnection() async throws {
        let suite = "FeishuLegacy." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        var requests = 0
        var lostLogin = false
        var user = "ou_example"
        var offline = false
        var switchedDuringCheck = false
        func connection() -> FeishuConnection {
            FeishuConnection(defaults: defaults,
                             oauth: .init(http: FeishuHTTP { _ in fatalError() }, now: { now }),
                             vault: .init(read: { fatalError() }, write: { _ in fatalError() })) { check in
                if lostLogin { throw FeishuOAuth.Failure.authorization }
                if check == .online {
                    requests += 1
                    try await Task.sleep(for: .milliseconds(10))
                    if offline { throw FeishuFailure.accountTimeout }
                    if switchedDuringCheck { return "ou_changed" }
                }
                return user
            }
        }
        let cli = connection()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { await cli.maintainJournalConnection(force: true) } }
        }
        precondition(requests == 1 && cli.mode == .legacy && cli.health == .verified)
        precondition(!String(describing: defaults.dictionaryRepresentation()).contains(user))
        await cli.maintainJournalConnection()
        precondition(requests == 1)
        now.addTimeInterval(21600)
        offline = true
        await cli.maintainJournalConnection()
        precondition(cli.health == .unavailable && requests == 2)
        let route = try await cli.authorizedAPI()
        precondition(route == nil && cli.mode == .legacy && !cli.requiresLogin)
        offline = false
        now.addTimeInterval(900)
        await cli.maintainJournalConnection()
        precondition(cli.health == .verified && requests == 3)
        lostLogin = true
        do { _ = try await cli.authorizedAPI(); preconditionFailure() }
        catch FeishuOAuth.Failure.authorization {}
        precondition(cli.health == .needsLogin)
        lostLogin = false
        user = "ou_other"
        let restarted = connection()
        do { _ = try await restarted.authorizedAPI(); preconditionFailure() }
        catch FeishuOAuth.Failure.authorization {}
        precondition(restarted.health == .differentAccount)
        user = "ou_example"
        switchedDuringCheck = true
        await restarted.maintainJournalConnection(force: true)
        precondition(restarted.health == .differentAccount)
        switchedDuringCheck = false
        await restarted.maintainJournalConnection(force: true)
        precondition(restarted.health == .verified && restarted.mode == .legacy)
        let bot = Data(#"{"ok":true,"identity":"bot","data":{"open_id":"ou_example"}}"#.utf8)
        do { _ = try FeishuAccountChatClient.verifiedUser(bot); preconditionFailure() }
        catch FeishuFailure.invalidResponse {}
        print("通过：飞书原连接只验证用户，合并并发检查、离线重试、换号保护与重启恢复。")
    }

    static func run() async throws {
        let name = "FeishuConnection." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let server = FakeServer()
        var store: Data?
        var time = Date(timeIntervalSince1970: 1700000000)
        var waits: [Int] = []
        let oauth = FeishuOAuth(http: FeishuHTTP { try await server.respond($0) }, now: { time }, wait: { waits.append($0) })
        var locked = false
        let vault = FeishuVault(read: { store }, write: {
            if locked { throw FeishuOAuth.Failure.storage }
            store = $0
        })
        func instance() -> FeishuConnection { FeishuConnection(defaults: defaults, oauth: oauth, vault: vault) }
        let legacy = instance()
        #if NEVEN_STANDALONE
        do { try await legacy.authorize(document: false) { _ in preconditionFailure() }; preconditionFailure() }
        catch FeishuOAuth.Failure.missing {}
        let number = await server.registrations
        precondition(number == 0 && store == nil)
        print("通过：独立版本不会注册应用或访问账号。")
        #else
        try await originalConnection()
        let original = try await legacy.authorizedAPI()
        precondition(original == nil)
        await server.set(spoof: true)
        do { try await legacy.authorize(document: false) { _ in preconditionFailure() }; preconditionFailure() }
        catch FeishuOAuth.Failure.malformed {}
        precondition(store == nil)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: defaults)
        let current = instance()
        do { _ = try await current.authorizedAPI(); preconditionFailure() } catch FeishuOAuth.Failure.missing {}
        await server.set(denied: true)
        var steps: [Bool] = []
        do {
            try await current.authorize(document: false) { step in
                steps.append(step.registering)
                if step.registering {
                    let items = URLComponents(url: step.url, resolvingAgainstBaseURL: false)!.queryItems!
                    precondition(items.contains(.init(name: "user_code", value: "one")))
                    precondition(items.contains(.init(name: "source", value: "括号清单")))
                    precondition(items.contains(.init(name: "name", value: "括号清单日记")))
                    let addon = items.first { $0.name == "addons" }!.value!
                    precondition(addon.hasPrefix("H4sI") && !addon.contains("="))
                }
            }
            preconditionFailure()
        } catch FeishuOAuth.Failure.denied {}
        precondition(current.hasClient && current.mode == .disconnected && steps == [true, false])
        await server.set(mismatch: true)
        do { try await current.authorize(document: false) { _ in }; preconditionFailure() }
        catch FeishuOAuth.Failure.differentUser {}
        precondition(current.mode == .disconnected && waits.contains(6))
        await server.set()
        try await current.authorize(document: false) { precondition(!$0.registering) }
        precondition(current.mode == .native && !current.documentAccess)
        let number = await server.registrations
        precondition(number == 2)
        precondition(!String(describing: defaults.dictionaryRepresentation()).contains("refresh0"))
        time.addTimeInterval(7201)
        let restarted = instance()
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask { try await restarted.authorizedAPI()?.openID == "ou_test" }
            }
            for try await ok in group { precondition(ok) }
        }
        let once = await server.rotations
        precondition(once == 1)
        let api = try await restarted.authorizedAPI()!
        await server.set(rejectOnce: true)
        _ = try await api.request("GET", "/open-apis/im/v1/messages/mget")
        let twice = await server.rotations
        precondition(twice == 2)
        time.addTimeInterval(21600)
        await server.offline(true)
        await restarted.maintainJournalConnection()
        precondition(restarted.health == .unavailable && !restarted.requiresLogin)
        await server.offline(false)
        locked = true
        await restarted.maintainJournalConnection(force: true)
        precondition(restarted.health == .unavailable && !restarted.requiresLogin)
        locked = false
        await restarted.maintainJournalConnection(force: true)
        let afterUnlock = await server.rotations
        precondition(restarted.health == .verified && afterUnlock == 3, "钥匙串恢复后先补写，不能重复使用已轮换的凭证")
        time.addTimeInterval(7201)
        await server.set(revoked: true)
        do { _ = try await restarted.authorizedAPI(); preconditionFailure() } catch FeishuOAuth.Failure.authorization {}
        precondition(restarted.requiresLogin && instance().requiresLogin)
        try restarted.disconnect()
        precondition(store == nil)
        do { _ = try await instance().authorizedAPI(); preconditionFailure() } catch FeishuOAuth.Failure.missing {}
        do { _ = try await api.request("GET", "/open-apis/im/v1/messages/mget"); preconditionFailure() } catch is CancellationError {}
        print("通过：新装隔离、授权域校验、注册后续接、权限拒绝、账号一致性、重启、并发续期、失效重试与断开。")
        #endif
    }
}
