import CryptoKit
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

enum FeishuIdentity: String, Codable, CaseIterable, Identifiable {
    case account, bot

    var id: String { rawValue }
    var label: String { self == .account ? "飞书账号" : "应用机器人" }
}

protocol FeishuHistorySource: Sendable {
    func page(chatID: String, start: Int, end: Int, pageToken: String?) async throws -> FeishuChatClient.Page
    func download(messageID: String, item: FeishuMediaReceipt.Item, in directory: URL) async throws -> URL
}

@MainActor
final class FeishuInbox: ObservableObject {
    struct Configuration: Codable, Equatable {
        let appID: String
        let chatID: String
        let enabledAt: Int
        var identity: FeishuIdentity?

        var resolvedIdentity: FeishuIdentity { identity ?? .bot }
    }

    @Published private(set) var configuration: Configuration?
    @Published private(set) var status = "尚未连接"

    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var lastCapturedAt: Date?

    private let store: CaptureStore
    private let preferences: UserDefaults
    private var syncTask: Task<Void, Never>?
    private var mediaTask: Task<Void, Never>?
    private var retryRequested = false
    private var activeClient: (any FeishuHistorySource)?
    private let mediaDirectory: URL
    private var retryObserver: NSObjectProtocol?
    static let retryNotification = Notification.Name("suishou.retryFeishuMedia")
    private static let configurationKey = "feishuInbox.configuration"
    private static let checkedKey = "feishuInbox.lastCheckedAt"
    private static let capturedKey = "feishuInbox.lastCapturedAt"
    private static let cursorKey = "feishuInbox.cursor"
    deinit { if let retryObserver { NotificationCenter.default.removeObserver(retryObserver) } }

    private static let formatKey = "feishuInbox.messageFormatVersion"
    private static let messageFormatVersion = 4
    private static let presetDisabledKey = "feishuInbox.presetDisabled"

    init(store: CaptureStore, preferences: UserDefaults = .standard, bundle: Bundle = .main, mediaDirectory: URL? = nil) {
        self.store = store
        self.preferences = preferences
        lastCheckedAt = preferences.object(forKey: Self.checkedKey) as? Date
        lastCapturedAt = preferences.object(forKey: Self.capturedKey) as? Date
        self.mediaDirectory = mediaDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/Imports/Feishu", isDirectory: true)
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        retryObserver = NotificationCenter.default.addObserver(forName: Self.retryNotification, object: nil, queue: .main) { [weak self] event in
            guard let messageID = event.userInfo?["messageID"] as? String,
                  let key = event.userInfo?["key"] as? String else { return }
            MainActor.assumeIsolated { self?.retryItem(messageID: messageID, key: key) }
        }
        if let data = preferences.data(forKey: Self.configurationKey) {
            configuration = try? JSONDecoder().decode(Configuration.self, from: data)
        } else if WorkspaceConfiguration.current.allowsLegacyDefaults(preferences),
                  !preferences.bool(forKey: Self.presetDisabledKey),
                  let chatID = bundle.object(forInfoDictionaryKey: "SuishouFeishuInboxChatID") as? String,
                  Self.validChatID(chatID) {
            let enabledAtText = bundle.object(forInfoDictionaryKey: "SuishouFeishuInboxEnabledAt") as? String
            let enabledAt = enabledAtText.flatMap(Int.init) ?? Int(Date().timeIntervalSince1970)
            let preset = Configuration(appID: "", chatID: chatID, enabledAt: enabledAt, identity: .account)
            if let data = try? JSONEncoder().encode(preset) {
                preferences.set(data, forKey: Self.configurationKey)
                configuration = preset
            }
        }
    }

    private static func validChatID(_ chatID: String) -> Bool {
        chatID.range(of: #"^oc_[a-zA-Z0-9]+$"#, options: .regularExpression) != nil
    }

    func configure(appID: String, secret: String, chatID: String, identity: FeishuIdentity = .bot) throws {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { throw FeishuFailure.configuration }
        let appID = identity == .bot ? appID.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let chatID = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validChatID(chatID) else {
            throw FeishuFailure.configuration
        }
        switch identity {
        case .account:
            guard FeishuAccountChatClient.findExecutable() != nil else { throw FeishuFailure.accountToolMissing }
        case .bot:
            guard appID.hasPrefix("cli_"), appID.count > 4 else { throw FeishuFailure.configuration }
            let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty {
                try FeishuKeychain.save(secret, for: appID)
            } else if FeishuKeychain.read(appID) == nil {
                throw FeishuFailure.missingSecret
            }
        }

        if configuration?.appID != appID || configuration?.chatID != chatID || configuration?.resolvedIdentity != identity {
            let updated = Configuration(appID: appID, chatID: chatID,
                                        enabledAt: Int(Date().timeIntervalSince1970),
                                        identity: identity)
            preferences.set(try JSONEncoder().encode(updated), forKey: Self.configurationKey)
            preferences.removeObject(forKey: Self.cursorKey)
            clearActivity()
            configuration = updated
        }

        syncTask?.cancel()
        syncTask = nil
        mediaTask?.cancel()
        mediaTask = nil
        retryRequested = false
        activeClient = nil
        start()
    }

    func disconnect() {
        syncTask?.cancel()
        syncTask = nil
        mediaTask?.cancel()
        mediaTask = nil
        retryRequested = false
        activeClient = nil
        if let configuration, configuration.resolvedIdentity == .bot { FeishuKeychain.delete(configuration.appID) }
        configuration = nil
        clearActivity()
        preferences.removeObject(forKey: Self.configurationKey)
        preferences.removeObject(forKey: Self.cursorKey)
        preferences.set(true, forKey: Self.presetDisabledKey)
        status = "尚未连接"
    }

    private func clearActivity() {
        lastCheckedAt = nil
        lastCapturedAt = nil
        preferences.removeObject(forKey: Self.checkedKey)
        preferences.removeObject(forKey: Self.capturedKey)
    }

    func start() {
        guard WorkspaceConfiguration.current.allowsPersonalConnections, syncTask == nil, let configuration else { return }
        let client: any FeishuHistorySource
        switch configuration.resolvedIdentity {
        case .account:
            guard let executable = FeishuAccountChatClient.findExecutable() else {
                status = FeishuFailure.accountToolMissing.localizedDescription
                return
            }
            client = FeishuAccountChatClient(executable: executable)
        case .bot:
            guard let secret = FeishuKeychain.read(configuration.appID) else {
                status = FeishuFailure.missingSecret.localizedDescription
                return
            }
            client = FeishuChatClient(appID: configuration.appID, secret: secret)
        }
        activeClient = client
        status = "正在连接飞书…"

        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll(configuration, with: client)
                self?.retryPending()
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
    }

    func poll(_ configuration: Configuration, with client: any FeishuHistorySource) async {
        let end = Int(Date().timeIntervalSince1970)
        // Replay after parser upgrades to collect messages older versions skipped.
        let formatChanged = preferences.integer(forKey: Self.formatKey) != Self.messageFormatVersion
        let previous = formatChanged ? 0 : preferences.integer(forKey: Self.cursorKey)
        let start = max(configuration.enabledAt, min(end, previous) - 120)
        guard start <= end, self.configuration == configuration, !Task.isCancelled else { return }
        defer {
            if self.configuration == configuration, !Task.isCancelled {
                let checked = Date()
                lastCheckedAt = checked
                preferences.set(checked, forKey: Self.checkedKey)
            }
        }

        do {
            var pageToken: String?
            var visited = Set<String>()
            var added = 0

            repeat {
                let page = try await client.page(chatID: configuration.chatID, start: start, end: end, pageToken: pageToken)
                try Task.checkCancellation()
                guard self.configuration == configuration else { return }
                for message in page.items ?? [] {
                    guard let draft = message.draft, draft.createdAt.timeIntervalSince1970 >= Double(configuration.enabledAt) else { continue }
                    let receipt = draft.media.isEmpty ? nil : FeishuMediaReceipt(messageID: message.messageId, chatID: configuration.chatID, items: draft.media)
                    if store.hasProcessed(draft.id) {
                        if formatChanged, let existing = store.records.first(where: { $0.id == draft.id }) {
                            if let formatting = draft.formatting,
                               !store.repairFeishuFormatting(for: draft.id, original: formatting.original,
                                                            title: formatting.title, markdown: formatting.markdown) {
                                throw FeishuFailure.localWrite
                            }
                            if let receipt, existing.feishuMedia == nil, !store.applyFeishuMedia(receipt, for: draft.id) {
                                throw FeishuFailure.localWrite
                            }
                        }
                        continue
                    }
                    let keyword = CaptureClassifier.leadingEntryKeyword(in: draft.text)
                    let text = keyword?.content ?? (draft.text.isEmpty ? draft.media.map(\.title).joined(separator: "、") : draft.text)
                    let isVoiceMessage = draft.text.isEmpty && draft.media.allSatisfy { $0.kind == .audio } && !draft.media.isEmpty
                    let kind = draft.kind ?? (isVoiceMessage ? .thought : draft.text.isEmpty ? .article : nil)
                    let formatting = draft.formatting
                    let formattedBody = formatting.map { format in
                        let markdown = keyword == nil ? format.markdown :
                            CaptureClassifier.leadingEntryKeyword(in: format.markdown)?.content ?? format.markdown
                        return (title: FeishuMessageFormatting.title(for: text), markdown: markdown)
                    }
                    let link = formatting.flatMap { CaptureClassifier.foundLink(in: $0.markdown) }
                    guard store.add(text, link: link, id: draft.id, capturedAt: draft.createdAt, kindOverride: kind,
                                    feishuMedia: receipt, formattedBody: formattedBody, origin: .feishuMessage) != nil else {
                        throw FeishuFailure.localWrite
                    }
                    let captured = Date()
                    lastCapturedAt = captured
                    preferences.set(captured, forKey: Self.capturedKey)
                    added += 1
                }
                if page.hasMore == true {
                    guard let next = page.pageToken, !next.isEmpty, visited.insert(next).inserted else {
                        throw FeishuFailure.invalidResponse
                    }
                    pageToken = next
                } else {
                    pageToken = nil
                }
            } while pageToken != nil

            preferences.set(max(previous, end), forKey: Self.cursorKey)
            preferences.set(Self.messageFormatVersion, forKey: Self.formatKey)
            if added > 0 {
                status = "已同步 · 本次存入 \(added) 条"
            } else {
                status = "已连接 · 等待新消息"
            }
        } catch {
            guard !Task.isCancelled, self.configuration == configuration else { return }
            if let error = error as? FeishuFailure {
                status = error.localizedDescription
            } else if case FeishuOAuth.Failure.authorization = error {
                status = "飞书登录已失效，请重新授权原账号。"
            } else if error is URLError {
                status = "连接飞书失败，稍后会自动重试。"
            } else {
                status = FeishuFailure.invalidResponse.localizedDescription
            }
        }
    }
    private func retryItem(messageID: String, key: String) {
        guard let record = store.records.first(where: { $0.feishuMedia?.messageID == messageID }),
              var receipt = record.feishuMedia, let index = receipt.items.firstIndex(where: { $0.key == key && $0.needsDownload }) else { return }
        guard activeClient != nil, receipt.chatID == configuration?.chatID else {
            receipt.items[index].lastError = "请先在飞书设置中连接原会话"
            _ = store.applyFeishuMedia(receipt, for: record.id)
            return
        }
        receipt.items[index].lastError = nil
        _ = store.applyFeishuMedia(receipt, for: record.id)
        if mediaTask != nil { retryRequested = true } else { retryPending() }
    }

    func retryPending() {
        guard mediaTask == nil, let configuration, let client = activeClient else { return }
        mediaTask = Task { [weak self] in
            await self?.downloadPending(configuration, with: client)
            guard !Task.isCancelled, let self else { return }
            self.mediaTask = nil
            if self.retryRequested {
                self.retryRequested = false
                self.retryPending()
            }
        }
    }

    func downloadPending(_ configuration: Configuration, with client: any FeishuHistorySource) async {
        let queue = store.records.compactMap { record -> (UUID, FeishuMediaReceipt)? in
            guard let receipt = record.feishuMedia, receipt.chatID == configuration.chatID,
                  receipt.items.contains(where: \.needsDownload) else { return nil }
            return (record.id, receipt)
        }
        for (id, receipt) in queue {
            for item in receipt.items where item.needsDownload {
                guard !Task.isCancelled, self.configuration == configuration else { return }
                guard store.records.contains(where: { $0.id == id }) else { break }
                do {
                    let file = try await FeishuMediaStorage.download(id: id, messageID: receipt.messageID, item: item,
                                                                    root: mediaDirectory, client: client)
                    try Task.checkCancellation()
                    guard self.configuration == configuration else { return }
                    guard var latest = store.records.first(where: { $0.id == id })?.feishuMedia,
                          let index = latest.items.firstIndex(where: { $0.key == item.key }), latest.items[index].needsDownload else { continue }
                    latest.items[index].lastError = nil
                    latest.items[index].localURL = file
                    guard store.applyFeishuMedia(latest, for: id, adding: [file]) else { throw FeishuFailure.localWrite }
                } catch {
                    guard !Task.isCancelled, self.configuration == configuration else { return }
                    guard var latest = store.records.first(where: { $0.id == id })?.feishuMedia,
                          let index = latest.items.firstIndex(where: { $0.key == item.key }), latest.items[index].needsDownload else { continue }
                    latest.items[index].lastError = (error as? FeishuFailure)?.localizedDescription ?? "下载未完成"
                    _ = store.applyFeishuMedia(latest, for: id)
                }
            }
        }
    }

}

enum FeishuFailure: LocalizedError {
    case configuration, missingSecret, keychain, invalidResponse, localWrite, accountToolMissing, accountReadFailed
    case accountLaunchFailed, accountTimeout
    case request(String, Int)

    var errorDescription: String? {
        switch self {
        case .configuration: "请检查会话 ID 和所选方式的连接信息。"
        case .missingSecret: "请填写飞书应用密钥。"
        case .keychain: "无法把密钥保存到 Mac 钥匙串。"
        case .invalidResponse: "飞书返回了无法读取的响应，稍后会自动重试。"
        case .localWrite: "收件箱保存失败，稍后会自动重试。"
        case .accountToolMissing: "找不到本机飞书命令行，请检查 lark-cli 是否已安装。"
        case .accountLaunchFailed: "无法启动飞书命令行，请检查 lark-cli 的安装和执行权限。"
        case .accountTimeout: "读取飞书会话超时，稍后会自动重试。"
        case .accountReadFailed: "飞书读取失败，请检查连接和读取权限。"
        case let .request(operation, code): "\(operation)失败（\(code)）。请检查应用凭证、权限和会话 ID。"
        }
    }
}

private enum FeishuKeychain {
    private static func query(_ appID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.neven.suishouinbox.feishu",
            kSecAttrAccount as String: appID
        ]
    }

    static func save(_ secret: String, for appID: String) throws {
        let query = query(appID)
        let value = Data(secret.utf8)
        let result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if result == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = value
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw FeishuFailure.keychain }
        } else if result != errSecSuccess {
            throw FeishuFailure.keychain
        }
    }

    static func read(_ appID: String) -> String? {
        var query = query(appID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ appID: String) {
        SecItemDelete(query(appID) as CFDictionary)
    }
}

actor FeishuChatClient: FeishuHistorySource {
    struct Page: Decodable, Sendable {
        let items: [Message]?
        let hasMore: Bool?
        let pageToken: String?
    }

    struct Message: Decodable, Sendable {
        struct Sender: Decodable, Sendable {
            let senderType: String?
            var id: String? = nil
            var idType: String? = nil

            var isUserOrBot: Bool {
                switch senderType {
                case "user", "app", "bot": true
                case nil, "", "unknown": idType == "app_id"
                default: false
                }
            }
        }
        struct Body: Decodable, Sendable { let content: String }
        struct Draft {
            let id: UUID
            let text: String
            let createdAt: Date
            let kind: CaptureKind?
            let media: [FeishuMediaReceipt.Item]
            let formatting: FeishuMessageFormatting?
        }

        let messageId: String
        let messagePosition: String?
        let chatDefaultName: String?
        let msgType: String
        let createTime: String
        let deleted: Bool?
        let sender: Sender?
        let body: Body?

        var draft: Draft? {
            guard !messageId.isEmpty, deleted != true, sender?.isUserOrBot == true,
                  let timestamp = Int64(createTime), let capture = extractedContent,
                  !capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !capture.media.isEmpty else { return nil }

            let bytes = Array(SHA256.hash(data: Data(("feishu:" + messageId).utf8)).prefix(16))
            let id = UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
            let capturedAt = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
            return Draft(id: id, text: capture.text, createdAt: capturedAt, kind: capture.kind, media: capture.media,
                         formatting: capture.formatting)
        }

        private typealias Content = (text: String, kind: CaptureKind?, media: [FeishuMediaReceipt.Item],
                                     formatting: FeishuMessageFormatting?)

        private var extractedContent: Content? {
            guard let body else { return nil }
            let data = Data(body.content.utf8)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            switch msgType {
            case "text":
                guard let message = try? decoder.decode(MessageText.self, from: data) else { return nil }
                let formatting = FeishuMessageFormatting.parse(message.text)
                let text = formatting?.plainText ?? message.text
                return (text, CaptureClassifier.explicitKind(in: text), [], formatting)
            case "image", "audio", "media", "file":
                guard let fields = try? decoder.decode(ResourceFields.self, from: data),
                      let media = fields.item(tag: msgType) else { return nil }
                return ("", nil, [media], nil)
            case "post":
                if let post = try? decoder.decode(FeishuPost.self, from: data) { return post.capture }
                if let localized = try? decoder.decode([String: FeishuPost].self, from: data) {
                    return Self.localizedPost(localized)?.capture
                }
                if let wrapped = try? decoder.decode(WrappedPost.self, from: data) {
                    return Self.localizedPost(wrapped.post)?.capture
                }
                return nil
            default:
                return nil
            }
        }

        private static func localizedPost(_ posts: [String: FeishuPost]) -> FeishuPost? {
            posts["zh_cn"] ?? posts["en_us"] ?? posts.keys.sorted().first.flatMap { posts[$0] }
        }

        private struct ResourceFields: Decodable {
            let fileKey: String?
            let imageKey: String?
            let fileName: String?

            func item(tag: String) -> FeishuMediaReceipt.Item? {
                let kind: FeishuMediaReceipt.Item.Kind
                switch tag {
                case "img", "image": kind = .image
                case "audio": kind = .audio
                case "media", "video": kind = .video
                case "file": kind = .file
                default: return nil
                }
                guard let key = kind == .image ? imageKey : fileKey, !key.isEmpty else { return nil }
                let name = fileName.flatMap { $0.isEmpty ? nil : FeishuMediaStorage.safeName($0) }
                return .init(key: key, kind: kind, filename: name)
            }
        }

        private struct MessageText: Decodable { let text: String }
        private struct WrappedPost: Decodable { let post: [String: FeishuPost] }

        private struct FeishuPost: Decodable {
            let title: String?
            let content: [[ParagraphElement]]

            var capture: Content {
                let heading = title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let lines = content.map { $0.compactMap(\.captureText).joined() }
                let original = combined(heading, lines: lines)
                let converted = zip(content, lines).map { paragraph, line in
                    paragraph.contains(where: { $0.tag == "code_block" }) ? nil : FeishuMessageFormatting.parse(line)
                }
                let body = zip(lines, converted).map { $1?.plainText ?? $0 }
                let text = combined(heading, lines: body)
                let formatting: FeishuMessageFormatting?
                if converted.contains(where: { $0 != nil }) {
                    let markdown = zip(lines, converted).map { $1?.markdown ?? $0 }
                    formatting = .init(original: original, plainText: text, markdown: combined(heading, lines: markdown))
                } else {
                    formatting = nil
                }
                let kind = CaptureClassifier.explicitKind(in: text)
                var keys = Set<String>()
                let files = content.flatMap { $0 }.compactMap { element in
                    ResourceFields(fileKey: element.fileKey, imageKey: element.imageKey, fileName: element.fileName).item(tag: element.tag)
                }.filter { keys.insert($0.key).inserted }
                return (text, kind, files, formatting)
            }

            private func combined(_ heading: String?, lines: [String]) -> String {
                let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return [heading, body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            }

            struct ParagraphElement: Decodable {
                let tag: String
                let text: String?
                let href: String?
                let userName: String?
                let fileKey: String?
                let fileName: String?
                let imageKey: String?

                var captureText: String? {
                    switch tag {
                    case "text", "md", "code_block":
                        return text
                    case "a":
                        guard let href, !href.isEmpty else { return text }
                        guard let text, !text.isEmpty, text != href else { return href }
                        return "\(text) \(href)"
                    case "at":
                        return userName.flatMap { $0.isEmpty ? nil : "@\($0)" }
                    default:
                        return nil
                    }
                }
            }
        }
    }

    private struct History: Decodable {
        let code: Int
        let data: Page?
    }

    private struct Credentials: Encodable {
        let grantType = "client_credentials"
        let scope = "im:message:readonly"
        let clientId: String
        let clientSecret: String
    }

    private struct Token: Decodable {
        let code: Int?
        let accessToken: String?
        let expiresIn: Int?
    }

    private let appID: String
    private let secret: String
    private let session: URLSession
    private var token: (value: String, expires: Date)?

    init(appID: String, secret: String, session: URLSession? = nil) {
        self.appID = appID
        self.secret = secret
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        self.session = session ?? URLSession(configuration: configuration)
    }

    func page(chatID: String, start: Int, end: Int, pageToken: String?) async throws -> Page {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "open.feishu.cn"
        url.path = "/open-apis/im/v1/messages"
        url.queryItems = [
            URLQueryItem(name: "container_id_type", value: "chat"),
            URLQueryItem(name: "container_id", value: chatID),
            URLQueryItem(name: "start_time", value: String(start)),
            URLQueryItem(name: "end_time", value: String(end)),
            URLQueryItem(name: "sort_type", value: "ByCreateTimeAsc"),
            URLQueryItem(name: "page_size", value: "50")
        ]
        if let pageToken { url.queryItems?.append(URLQueryItem(name: "page_token", value: pageToken)) }
        guard let requestURL = url.url else { throw FeishuFailure.configuration }

        for attempt in 0...1 {
            var request = URLRequest(url: requestURL)
            request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let history = try? decode(History.self, from: data)
            if (status == 401 || history?.code == 99991663 || history?.code == 99991668), attempt == 0 {
                token = nil
                continue
            }
            guard (200..<300).contains(status), history?.code == 0, let page = history?.data else {
                throw FeishuFailure.request("读取飞书单聊", history?.code ?? status)
            }
            return page
        }
        throw FeishuFailure.invalidResponse
    }

    func download(messageID: String, item: FeishuMediaReceipt.Item, in directory: URL) async throws -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard [messageID, item.key].allSatisfy({ !$0.isEmpty && $0.rangeOfCharacter(from: allowed.inverted) == nil }) else {
            throw FeishuFailure.invalidResponse
        }
        var address = URLComponents()
        address.scheme = "https"
        address.host = "open.feishu.cn"
        address.path = "/open-apis/im/v1/messages/\(messageID)/resources/\(item.key)"
        address.queryItems = [URLQueryItem(name: "type", value: item.kind == .image ? "image" : "file")]
        guard let url = address.url else { throw FeishuFailure.invalidResponse }
        for attempt in 0...1 {
            var request = URLRequest(url: url)
            request.timeoutInterval = 90
            request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
            let (temporary, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var apiError: Int?
            if response.mimeType == "application/json",
               (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") == nil,
               let size = try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 32_768,
               let data = try? Data(contentsOf: temporary),
               let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               envelope["msg"] is String, let code = envelope["code"] as? Int, code != 0 {
                apiError = code
            }
            if (status == 401 || apiError == 99991663 || apiError == 99991668) && attempt == 0 { token = nil; continue }
            guard (200..<300).contains(status), apiError == nil else { throw FeishuFailure.request("下载附件", apiError ?? status) }
            var name = item.filename ?? response.suggestedFilename ?? item.kind.label
            if (name as NSString).pathExtension.isEmpty, let mime = response.mimeType,
               let ext = UTType(mimeType: mime)?.preferredFilenameExtension { name += "." + ext }
            let result = directory.appendingPathComponent(FeishuMediaStorage.safeName(name))
            try FileManager.default.moveItem(at: temporary, to: result)
            return result
        }
        throw FeishuFailure.invalidResponse
    }

    private func accessToken() async throws -> String {
        if let token, token.expires > Date() { return token.value }
        var request = URLRequest(url: URL(string: "https://accounts.feishu.cn/oauth/v3/token")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(Credentials(clientId: appID, clientSecret: secret))
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let signed = try? decode(Token.self, from: data)
        guard (200..<300).contains(status), (signed?.code ?? 0) == 0,
              let value = signed?.accessToken, !value.isEmpty, let seconds = signed?.expiresIn else {
            throw FeishuFailure.request("飞书认证", signed?.code ?? status)
        }
        token = (value, Date().addingTimeInterval(Double(max(0, seconds - 60))))
        return value
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }
}

enum FeishuMediaStorage {
    static func safeName(_ value: String) -> String {
        let leaf = (value.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        var result = leaf.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if result.isEmpty { result = "附件" }
        // macOS limits a path component by its encoded byte length.
        while result.utf8.count > 210 { result.removeLast() }
        return result.isEmpty ? "附件" : result
    }

    static func download(id: UUID, messageID: String, item: FeishuMediaReceipt.Item,
                         root: URL, client: any FeishuHistorySource) async throws -> URL {
        let manager = FileManager.default
        let parent = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let digest = SHA256.hash(data: Data(item.key.utf8)).map { String(format: "%02x", $0) }.joined()
        let final = parent.appendingPathComponent(digest, isDirectory: true)
        // The whole slot is atomically moved only after a successful download. Reuse it following a crash.
        if let cached = try? onlyFile(in: final) { return cached }
        let stage = parent.appendingPathComponent(".download-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }
        let downloaded = try await client.download(messageID: messageID, item: item, in: stage)
        try Task.checkCancellation()
        let actual = try onlyFile(in: stage)
        guard actual.standardizedFileURL == downloaded.standardizedFileURL else { throw FeishuFailure.invalidResponse }
        let size = try actual.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard item.kind == .file || size > 0 else {
            throw FeishuFailure.invalidResponse
        }
        let ext = actual.pathExtension
        var named = item.filename ?? (item.kind == .file ? actual.lastPathComponent : item.kind.label)
        if (named as NSString).pathExtension.isEmpty {
            if let inferred = inferredExtension(file: actual, kind: item.kind) { named += "." + inferred }
            else if !ext.isEmpty { named += "." + ext }
        }
        let target = stage.appendingPathComponent(safeName(named))
        if target != actual { try manager.moveItem(at: actual, to: target) }
        try manager.moveItem(at: stage, to: final)
        return final.appendingPathComponent(target.lastPathComponent)
    }

    static func onlyFile(in directory: URL) throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard files.count == 1, let file = files.first else { throw FeishuFailure.invalidResponse }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false, values.fileSize != nil else { throw FeishuFailure.invalidResponse }
        return file
    }

    private static func inferredExtension(file: URL, kind: FeishuMediaReceipt.Item.Kind) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 32) else { return nil }
        if bytes.starts(with: [0x89,0x50,0x4e,0x47]) { return "png" }
        if bytes.starts(with: [0xff,0xd8,0xff]) { return "jpg" }
        if bytes.starts(with: Data("GIF8".utf8)) { return "gif" }
        if bytes.starts(with: Data("OggS".utf8)) { return "ogg" }
        if bytes.starts(with: Data("#!AMR".utf8)) { return "amr" }
        if bytes.starts(with: Data("ID3".utf8)) { return "mp3" }
        if bytes.dropFirst(4).starts(with: Data("ftyp".utf8)) {
            if kind == .image { return "heic" }
            return kind == .audio ? "m4a" : "mp4"
        }
        return nil
    }
}
