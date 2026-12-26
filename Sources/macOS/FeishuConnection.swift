import Combine
import Foundation
import Security

/// The app credentials and the rotating token pair are never included in
/// UserDefaults, journal archives, diagnostic messages or iCloud snapshots.
struct FeishuVault {
    var read: () throws -> Data?
    var write: (Data?) throws -> Void

    static let keychain = Self(read: {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let payload = result as? Data else { throw FeishuOAuth.Failure.storage }
        return payload
    }, write: { payload in
        guard let payload else {
            let status = SecItemDelete(key as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw FeishuOAuth.Failure.storage }
            return
        }
        let attributes = [kSecValueData as String: payload]
        let result = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            var item = key
            item[kSecAttrLabel as String] = "Neven · 飞书日记"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecValueData as String] = payload
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw FeishuOAuth.Failure.storage }
        } else if result != errSecSuccess { throw FeishuOAuth.Failure.storage }
    })

    private static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.neven.suishouinbox.feishu-journal",
         kSecAttrAccount as String: "diary-v1",
         kSecAttrSynchronizable as String: false]
    }
}

@MainActor
final class FeishuConnection: ObservableObject {
    enum Mode: String { case legacy, native, disconnected }
    enum Health { case unchecked, verified, unavailable, needsLogin, differentAccount, missingTool }
    typealias LegacyIdentity = (FeishuAccountChatClient.IdentityCheck) async throws -> String
    private struct Account: Codable {
        var client: FeishuOAuth.Client
        var grant: FeishuOAuth.Grant?
    }
    private static let key = "neven.diary.feishu.route"
    static let shared = FeishuConnection()
    @Published private(set) var mode: Mode
    @Published private(set) var challenge: FeishuOAuth.Challenge?
    @Published private(set) var busy = false
    @Published private(set) var warning: String?
    @Published private(set) var requiresLogin = false
    @Published private(set) var hasClient: Bool
    @Published private(set) var documentAccess: Bool
    @Published private(set) var health = Health.unchecked
    @Published private(set) var checking = false
    private let legacyIdentity: LegacyIdentity
    private var maintenance: Task<Void, Never>?
    private var lastCheck: Date?
    private static let legacyAccountKey = key + ".verifiedAccount"
    private let defaults: UserDefaults
    private let oauth: FeishuOAuth
    private let vault: FeishuVault
    private var generation = UUID()
    private var refresh: Task<FeishuOAuth.Grant, Error>?
    private var login: Task<Void, Never>?
    private var loginID: UUID?
    private var cached: Account?
    private var pendingRotation: Account?

    init(defaults: UserDefaults = .standard, oauth: FeishuOAuth = .init(http: FeishuHTTP()),
         vault: FeishuVault = .keychain,
         legacyIdentity: @escaping LegacyIdentity = FeishuAccountChatClient.journalIdentity) {
        self.legacyIdentity = legacyIdentity
        self.defaults = defaults
        self.oauth = oauth
        self.vault = vault
        let config = WorkspaceConfiguration.current
        let saved = defaults.string(forKey: Self.key)
        // Only an existing installation that never migrated may use its
        // old login. Expiry, disconnect and permission errors fail closed.
        if !config.allowsPersonalConnections { mode = .disconnected }
        else if let saved { mode = Mode(rawValue: saved) ?? .disconnected }
        else { mode = config.allowsLegacyDefaults(defaults) ? .legacy : .disconnected }
        hasClient = config.allowsPersonalConnections && defaults.bool(forKey: Self.key + ".client")
        documentAccess = config.allowsPersonalConnections && defaults.bool(forKey: Self.key + ".document")
        requiresLogin = defaults.bool(forKey: Self.key + ".expired") && mode == .native
    }

    func connect(document: Bool, connected: @escaping () -> Void) {
        guard !busy, WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        let id = UUID()
        loginID = id
        warning = nil
        busy = true
        login = Task {
            defer {
                if loginID == id {
                    busy = false
                    challenge = nil
                    login = nil
                    loginID = nil
                }
            }
            do {
                try await authorize(document: document) { [weak self] challenge in
                    guard self?.loginID == id else { throw CancellationError() }
                    self?.challenge = challenge
                }
                if loginID == id { connected() }
            } catch is CancellationError {} catch {
                if loginID == id { warning = error.localizedDescription }
            }
        }
    }

    func cancel() {
        loginID = nil
        login?.cancel()
        login = nil
        busy = false
        challenge = nil
    }

    func disconnect() throws {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        cancel()
        try vault.write(nil)
        invalidate()
        cached = nil
        remember(.disconnected)
        setExpired(false)
        warning = nil
    }

    private func invalidate() {
        generation = UUID()
        maintenance?.cancel()
        maintenance = nil
        checking = false
        health = .unchecked
        lastCheck = nil
        pendingRotation = nil
        refresh?.cancel()
        refresh = nil
    }

    private func remember(_ route: Mode) {
        if route != .legacy { defaults.removeObject(forKey: Self.legacyAccountKey) }
        defaults.set(route.rawValue, forKey: Self.key)
        hasClient = cached != nil
        documentAccess = cached?.grant?.client.scopes.contains("docx:document:readonly") == true
        defaults.set(hasClient, forKey: Self.key + ".client")
        defaults.set(documentAccess, forKey: Self.key + ".document")
        mode = route
    }

    private func setExpired(_ expired: Bool) {
        requiresLogin = expired
        defaults.set(expired, forKey: Self.key + ".expired")
    }

    private func load() throws -> Account? {
        if let pendingRotation {
            // The provider has already invalidated the old refresh token. Retry
            // the Keychain write before issuing another rotation.
            try save(pendingRotation)
            self.pendingRotation = nil
        }
        if let cached { return cached }
        guard let data = try vault.read() else { return nil }
        guard let account = try? JSONDecoder().decode(Account.self, from: data) else { throw FeishuOAuth.Failure.storage }
        cached = account
        return account
    }

    private func save(_ account: Account) throws {
        try vault.write(JSONEncoder().encode(account))
        cached = account
    }

    func authorize(document: Bool, show: (FeishuOAuth.Challenge) throws -> Void) async throws {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { throw FeishuOAuth.Failure.missing }
        let version = generation
        let previous = try load()
        let requested = FeishuOAuth.scopes(document: document)
        let client: FeishuOAuth.Client
        if let prior = previous?.client, Set(requested).isSubset(of: prior.scopes) {
            client = prior
        } else {
            client = try await oauth.register(scopes: requested, existing: previous?.client, show: show)
            try Task.checkCancellation()
            guard version == generation else { throw CancellationError() }
            // If the browser closes between app creation and user consent,
            // resume with this app instead of creating another one.
            try save(Account(client: client, grant: cached?.grant))
            remember(mode)
        }
        try Task.checkCancellation()
        let grant = try await oauth.authorize(client, show: show)
        try Task.checkCancellation()
        guard version == generation else { throw CancellationError() }
        guard previous?.grant == nil || previous?.grant?.openID == grant.openID else { throw FeishuOAuth.Failure.differentUser }
        try save(Account(client: client, grant: grant))
        invalidate()
        remember(.native)
        setExpired(false)
        health = .verified
        lastCheck = oauth.now()
        warning = nil
    }

    /// Called by the enabled diary worker, or explicitly from the connection
    /// row. A failed health check never disables a source or changes its route.
    func maintainJournalConnection(force: Bool = false) async {
        guard !Task.isCancelled, !busy, mode != .disconnected,
              WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        if let maintenance { await maintenance.value; return }
        let interval: TimeInterval = health == .verified ? 6 * 3600 : 15 * 60
        if !force, let lastCheck, (0..<interval).contains(oauth.now().timeIntervalSince(lastCheck)) { return }
        let version = generation
        checking = true
        let task = Task {
            defer {
                if version == generation {
                    checking = false
                    maintenance = nil
                }
            }
            do {
                if mode == .legacy {
                    let before = try await legacyIdentity(.local)
                    try checkLegacyAccount(before)
                    let verified = try await legacyIdentity(.online)
                    let after = try await legacyIdentity(.local)
                    guard generation == version, !Task.isCancelled else { return }
                    guard before == verified, after == verified else { throw FeishuOAuth.Failure.differentUser }
                    // Never bind an unverified 'auth status' ID. It can remain
                    // in the CLI even after the user's access has been removed.
                    defaults.set(JournalSignal.fingerprint([verified]), forKey: Self.legacyAccountKey)
                } else if let api = try await authorizedAPI() {
                    let info = try await api.request("GET", "/open-apis/authen/v1/user_info")
                    guard let user = info["open_id"] as? String else { throw FeishuFailure.invalidResponse }
                    guard user == api.openID else { throw FeishuOAuth.Failure.differentUser }
                }
                guard generation == version, !Task.isCancelled else { return }
                health = .verified
            } catch is CancellationError { return }
            catch {
                guard generation == version, !Task.isCancelled else { return }
                switch error {
                case FeishuOAuth.Failure.differentUser:
                    health = .differentAccount
                    if mode == .native { setExpired(true) }
                case FeishuOAuth.Failure.authorization, FeishuOAuth.Failure.insufficient:
                    health = .needsLogin
                case FeishuFailure.accountToolMissing: health = .missingTool
                default: health = .unavailable
                }
            }
            lastCheck = oauth.now()
        }
        maintenance = task
        await task.value
    }

    private func checkLegacyAccount(_ id: String) throws {
        guard id.hasPrefix("ou_") else { throw FeishuFailure.invalidResponse }
        if let pinned = defaults.string(forKey: Self.legacyAccountKey),
           pinned != JournalSignal.fingerprint([id]) { throw FeishuOAuth.Failure.differentUser }
    }

    func authorizedAPI() async throws -> FeishuAPI? {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { throw FeishuOAuth.Failure.missing }
        if mode == .legacy {
            let version = generation
            // Never gate ordinary reads on network health. Check the current
            // local identity independently, including after a restart.
            if health == .differentAccount { throw FeishuOAuth.Failure.authorization }
            if defaults.string(forKey: Self.legacyAccountKey) != nil {
                do {
                    let current = try await legacyIdentity(.local)
                    guard generation == version, !Task.isCancelled else { throw CancellationError() }
                    try checkLegacyAccount(current)
                } catch {
                    guard generation == version, !Task.isCancelled else { throw CancellationError() }
                    switch error {
                    case FeishuOAuth.Failure.differentUser: health = .differentAccount
                    case FeishuOAuth.Failure.authorization: health = .needsLogin
                    default: throw error
                    }
                    throw FeishuOAuth.Failure.authorization
                }
            }
            return nil
        }
        guard mode == .native else { throw FeishuOAuth.Failure.missing }
        let current = try await validGrant()
        let version = generation
        return FeishuAPI(openID: current.openID) { [weak self] method, path, query, body in
            guard let self else { throw CancellationError() }
            return try await self.request(method, path, query: query, body: body, version: version)
        }
    }

    private func validGrant(replacing stale: String? = nil) async throws -> FeishuOAuth.Grant {
        guard mode == .native, !requiresLogin else { throw FeishuOAuth.Failure.authorization }
        if let refresh { return try await refresh.value }
        guard let account = try load(), let grant = account.grant else {
            setExpired(true)
            throw FeishuOAuth.Failure.authorization
        }
        if grant.token.access != stale && grant.token.expires.timeIntervalSince(oauth.now()) > 180 { return grant }
        let version = generation
        // Feishu refresh tokens are single use. All requests (including
        // independent source checks) await the same rotation and Keychain write.
        let task = Task<FeishuOAuth.Grant, Error> {
            defer { if version == generation { refresh = nil } }
            do {
                let next = try await oauth.renew(grant)
                guard version == generation else { throw CancellationError() }
                let rotated = Account(client: cached?.client ?? account.client, grant: next)
                pendingRotation = rotated
                try save(rotated)
                pendingRotation = nil
                return next
            } catch let failure as FeishuOAuth.Failure {
                if version == generation && (failure == .authorization || failure == .insufficient) { setExpired(true) }
                throw failure
            }
        }
        refresh = task
        return try await task.value
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem], body: [String: Any]?,
                         version: UUID) async throws -> [String: Any] {
        var rejected: String?
        while true {
            try Task.checkCancellation()
            guard version == generation else { throw CancellationError() }
            let grant = try await validGrant(replacing: rejected)
            guard version == generation else { throw CancellationError() }
            do {
                let result = try await oauth.http.data(method, path, token: grant.token.access, query: query, body: body)
                try Task.checkCancellation()
                guard version == generation else { throw CancellationError() }
                return result
            } catch FeishuHTTP.Failure.invalidToken {
                guard version == generation else { throw CancellationError() }
                if rejected != nil {
                    setExpired(true)
                    throw FeishuOAuth.Failure.authorization
                }
                rejected = grant.token.access
            }
        }
    }
}
