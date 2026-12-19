import AppKit
import Combine
import Darwin
import Security
import UniformTypeIdentifiers

private struct JournalDatabaseSettingError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// The selected source and its authorization form a single Keychain item. Cancelling either panel,
// failing validation, or failing a Keychain update leaves the previous pair intact.
struct WeChatJournalDatabaseGrant: Codable {
    enum Authorization: Codable {
        case readable
        case secret(String)
        case file(Data)
    }
    let source: Data
    let name: String
    let authorization: Authorization
    var authorizationID: UUID? = UUID()
    var originalRootPath: String?

    static func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                       relativeTo: nil, bookmarkDataIsStale: &stale).standardizedFileURL
    }

    static func databaseRoot(in selected: URL) throws -> (url: URL, encrypted: Bool) {
        let fm = FileManager.default
        let folder = selected.standardizedFileURL.resolvingSymlinksInPath()
        for root in [folder, folder.appendingPathComponent("db_storage", isDirectory: true)] {
            let messages = root.appendingPathComponent("message", isDirectory: true)
            guard let children = try? fm.contentsOfDirectory(at: messages, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            var files = children.filter { $0.lastPathComponent.range(of: #"^message_[0-9]+\.db$"#, options: .regularExpression) != nil }
            guard !files.isEmpty else { continue }
            files += ["session/session.db", "contact/contact.db"].map { root.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
            let signature = Data("SQLite format 3\0".utf8)
            let encrypted = try files.contains { file in
                guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
                      try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw JournalDatabaseSettingError("所选目录里有不可读取的数据库文件。")
                }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                guard let header = try handle.read(upToCount: signature.count), header.count == signature.count else {
                    throw JournalDatabaseSettingError("微信数据库文件不完整，请重新选择。")
                }
                return header != signature
            }
            return (root, encrypted)
        }
        throw JournalDatabaseSettingError("请选择包含 db_storage 的微信账号目录，或含 message 子目录的数据库文件夹。")
    }

    static func validRelativePath(_ value: String) -> Bool {
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        return value.hasSuffix(".db") && !value.contains("\\") && !value.contains("\0") && !segments.isEmpty
            && segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func normalizedSecret(_ value: String) throws -> String {
        if value.hasPrefix("pass:") {
            guard value.utf8.count > 5, !value.contains("\0") else { throw JournalDatabaseSettingError("请输入有效的 SQLCipher 口令。") }
            return value
        }
        let candidate = value.hasPrefix("raw:") ? String(value.dropFirst(4)) : value
        let raw = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [64, 96].contains(raw.utf8.count), raw.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw JournalDatabaseSettingError("原始密钥应为 64 或 96 位十六进制；JSON 中的口令使用 pass: 前缀。")
        }
        return "raw:" + raw.lowercased()
    }

    static func readMap(at url: URL) throws -> [String: String] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 2 * 1024 * 1024 else {
            throw JournalDatabaseSettingError("请选择 2 MB 以内的 JSON 授权文件。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: 2 * 1024 * 1024 + 1), bytes.count <= 2 * 1024 * 1024,
              let mapping = try? JSONDecoder().decode([String: String].self, from: bytes), !mapping.isEmpty,
              mapping.keys.allSatisfy(validRelativePath) else {
            throw JournalDatabaseSettingError("授权文件应将每个 .db 相对路径映射到对应密钥或带 pass: 前缀的口令。")
        }
        return try mapping.mapValues(normalizedSecret)
    }

    private func selectedRoot(matching root: URL) throws -> URL {
        let selected = try Self.resolve(source).resolvingSymlinksInPath()
        let input = root.standardizedFileURL.resolvingSymlinksInPath()
        let isAccount = selected.lastPathComponent == "db_storage" && selected.deletingLastPathComponent().path == input.path
            && !FileManager.default.fileExists(atPath: input.appendingPathComponent("message").path)
        guard input.path == selected.path || isAccount else {
            throw JournalDatabaseSettingError("请求的数据库不属于当前选定的微信来源。")
        }
        return selected
    }

    func revision(for root: URL) throws -> String {
        _ = try selectedRoot(matching: root)
        let id = authorizationID?.uuidString ?? "v1"
        guard case .file(let bookmark) = authorization else { return id }
        let url = try Self.resolve(bookmark)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw JournalDatabaseSettingError("无法读取当前授权文件，请重新选择。")
        }
        return [id, String(metadata.st_dev), String(metadata.st_ino), String(metadata.st_size),
                String(metadata.st_mtimespec.tv_sec), String(metadata.st_mtimespec.tv_nsec),
                String(metadata.st_ctimespec.tv_sec), String(metadata.st_ctimespec.tv_nsec)].joined(separator: ":")
    }

    func credential(for relativePath: String, root: URL) throws -> String? {
        let selected = try selectedRoot(matching: root)
        guard Self.validRelativePath(relativePath) else {
            throw JournalDatabaseSettingError("所请求的数据库相对路径无效。")
        }
        let file = selected.appendingPathComponent(relativePath).standardizedFileURL
        guard file.path == file.resolvingSymlinksInPath().path else {
            throw JournalDatabaseSettingError("数据库路径包含符号链接，请重新选择原始目录。")
        }
        switch authorization {
        case .readable: return nil
        case .secret(let value): return value
        case .file(let bookmark):
            let items = try Self.readMap(at: Self.resolve(bookmark))
            guard let value = items[relativePath] else { throw JournalDatabaseSettingError("所选 JSON 授权文件缺少此数据库的条目。") }
            return value
        }
    }
}

@MainActor
final class WeChatJournalDatabaseSettings: ObservableObject {
    static let shared = WeChatJournalDatabaseSettings()
    @Published private(set) var sourceName: String?
    @Published private(set) var status = ""

    private nonisolated static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.neven.suishouinbox.wechat-journal",
         kSecAttrAccount as String: "database-source-v1"]
    }

    private nonisolated static func load() throws -> WeChatJournalDatabaseGrant? {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { return nil }
        var query = self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data,
              let grant = try? JSONDecoder().decode(WeChatJournalDatabaseGrant.self, from: data) else {
            throw JournalDatabaseSettingError("无法访问 NowDot 的钥匙串配置，请解锁钥匙串或重新选择来源。")
        }
        return grant
    }

    private nonisolated static func store(_ grant: WeChatJournalDatabaseGrant) throws {
        let data = try JSONEncoder().encode(grant)
        var attributes = [kSecValueData as String: data] as [String: Any]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        if updated == errSecItemNotFound {
            attributes.merge(query) { $1 }
            attributes[kSecAttrLabel as String] = "Neven · 微信日记数据库"
            if SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess { return }
        }
        throw JournalDatabaseSettingError("未能保存到本机钥匙串，原有的微信来源设置已保留。")
    }

    private init() {
        do { sourceName = try Self.load()?.name }
        catch {
            if Self.hasSelectedSource { sourceName = "已保存的数据库来源" }
            status = error.localizedDescription
        }
    }

    nonisolated static var hasSelectedSource: Bool {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { return false }
        var query = self.query
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) != errSecItemNotFound
    }

    nonisolated static var sourceURL: URL? {
        guard let grant = try? load(), let url = try? WeChatJournalDatabaseGrant.resolve(grant.source),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    nonisolated static func credential(for relativePath: String, root: URL) throws -> String? {
        try load()?.credential(for: relativePath, root: root)
    }

    nonisolated static func revision(for root: URL) throws -> String {
        guard let grant = try load() else { throw JournalDatabaseSettingError("请先选择微信数据库来源。") }
        return try grant.revision(for: root)
    }

    private nonisolated static func cacheRootsOfSelection() -> Set<URL> {
        guard let grant = try? load() else { return [] }
        var roots = Set<URL>()
        if let url = try? WeChatJournalDatabaseGrant.resolve(grant.source) { roots.insert(url) }
        if let path = grant.originalRootPath { roots.insert(URL(fileURLWithPath: path, isDirectory: true)) }
        return roots
    }

    @discardableResult func chooseSource() -> Bool {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { return false }
        status = ""
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择本机微信的账号目录、db_storage 或可读的数据库副本。"
        panel.directoryURL = Self.sourceURL ?? suggestedDirectory()
        guard panel.runModal() == .OK, let selected = panel.url else { return false }
        do {
            let access = selected.startAccessingSecurityScopedResource()
            defer { if access { selected.stopAccessingSecurityScopedResource() } }
            let (root, encrypted) = try WeChatJournalDatabaseGrant.databaseRoot(in: selected)
            guard let authorization = try encrypted ? askAuthorization() : .readable else { return false }
            let name = root.lastPathComponent == "db_storage" ? root.deletingLastPathComponent().lastPathComponent : root.lastPathComponent
            let grant = try WeChatJournalDatabaseGrant(source: WeChatJournalDatabaseGrant.bookmark(root), name: name,
                                                       authorization: authorization, originalRootPath: root.path)
            let previousRoots = Self.cacheRootsOfSelection()
            try Self.store(grant)
            WeChatJournalSource.preferSelectedDatabase()
            for previous in previousRoots where previous.resolvingSymlinksInPath().path != root.path {
                Task { await WeChatJournalLocalDatabase.discardCache(for: previous) }
            }
            sourceName = name
            status = encrypted ? "已保存来源，读取日记时将验证解锁资料。" : "已选择可读的数据库副本。"
            WeChatJournalSchedule.shared.exportFolderDidChange()
            return true
        } catch let error as JournalDatabaseSettingError { status = error.localizedDescription }
        catch { status = "无法读取所选目录或文件，请检查权限后重试。" }
        return false
    }

    private func suggestedDirectory() -> URL? {
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        let accounts = items.map { $0.appendingPathComponent("db_storage", isDirectory: true) }.filter { fm.fileExists(atPath: $0.path) }
        return accounts.count == 1 ? accounts[0] : base
    }

    private func askAuthorization() throws -> WeChatJournalDatabaseGrant.Authorization? {
        let alert = NSAlert()
        alert.messageText = "解锁所选的微信数据库"
        alert.informativeText = "请选择你为这个来源提供的解锁资料。"
        let kind = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        kind.addItems(withTitles: ["SQLCipher 口令", "原始十六进制密钥", "按数据库提供 JSON 文件"])
        alert.accessoryView = kind
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        if kind.indexOfSelectedItem == 2 {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.prompt = "使用此文件"
            panel.message = #"JSON 示例：{"message/message_0.db":"raw:…","session/session.db":"pass:…"}。后续读取会使用此文件中的当前值。"#
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            _ = try WeChatJournalDatabaseGrant.readMap(at: url)
            return .file(try WeChatJournalDatabaseGrant.bookmark(url))
        }
        let raw = kind.indexOfSelectedItem == 1
        let prompt = NSAlert()
        prompt.messageText = raw ? "输入原始密钥" : "输入 SQLCipher 口令"
        prompt.informativeText = raw ? "输入 64 位十六进制密钥，或带盐的 96 位十六进制密钥。密钥保存在本机钥匙串。" : "此数据库的口令将保存在本机钥匙串。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        prompt.accessoryView = field
        prompt.window.initialFirstResponder = field
        prompt.addButton(withTitle: "使用此来源")
        prompt.addButton(withTitle: "取消")
        defer { field.stringValue = "" }
        guard prompt.runModal() == .alertFirstButtonReturn else { return nil }
        return .secret(try WeChatJournalDatabaseGrant.normalizedSecret((raw ? "raw:" : "pass:") + field.stringValue))
    }

    @discardableResult func forgetSource() -> Bool {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { return false }
        status = ""
        let previousRoots = Self.cacheRootsOfSelection()
        let code = SecItemDelete(Self.query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { status = "未能移除钥匙串中的来源，请解锁后重试。"; return false }
        sourceName = nil
        for previous in previousRoots { Task { await WeChatJournalLocalDatabase.discardCache(for: previous) } }
        status = previousRoots.isEmpty ? "已移除数据库来源。" : "已移除来源，NowDot 将清理该来源的本地读取缓存。"
        WeChatJournalSchedule.shared.exportFolderDidChange()
        return true
    }
}
