import Foundation

/// Explicitly authorized, continuously published exports only. The saved
/// bookmark and pinned source are one preference, independent of producer
/// configuration. No chat content, source credentials or executable paths.
struct WeChatSubscription: Codable, Sendable {
    private static let key = "neven.journal.authorizedExport.v1"
    private let bookmark: Data
    let fingerprint: String
    let folderName: String
    let count: Int
    // Old format AI flags never imply permission for an API recipient.
    private enum Mode: String, Codable { case dailyLocal, dailyAI, publishedLocal, publishedAI }
    private var mode: Mode?
    private(set) var unresolvedGroups: Bool?
    private var ownerFingerprint: String?
    let publishedAt: Date?
    var published: Bool { mode == .publishedLocal || mode == .publishedAI }
    var localOnly: Bool { mode == .publishedLocal || mode == .dailyLocal }
    var sourceName: String { published ? "vchat 快照" : "按日导出 · " + folderName }
    func processing(onDevice: Bool) -> Self {
        var copy = self
        if published { copy.mode = onDevice ? .publishedLocal : .publishedAI }
        else { copy.mode = onDevice ? .dailyLocal : .dailyAI }
        return copy
    }

    enum Issue: LocalizedError {
        case invalidFolder, changed, unavailable, disabled, noDailySource
        var errorDescription: String? {
            switch self {
            case .invalidFolder: "请使用原始来源文件夹，不支持快捷方式或符号链接。"
            case .changed: "授权的文件夹已失效或不可访问，请重新选择。"
            case .unavailable: "无法保存导出来源，请重新选择文件夹。"
            case .disabled: "微信来源已断开，请重新连接。"
            case .noDailySource: "请选择按日期持续更新的上级文件夹，单日文件不能用于每日自动生成。"
            }
        }
    }

    static func hasPublication(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("vchat-snapshot.json").path)
    }

    static func publishedRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let control = home.resolvingSymlinksInPath().appendingPathComponent(".vchat/data", isDirectory: true)
        guard hasPublication(control), control.resolvingSymlinksInPath().path == control.path else { return nil }
        return control
    }

    static func suggestedRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        publishedRoot(home: home) ?? dailyRoot(home: home)
    }

    static func dailyRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let root = home.appendingPathComponent(".local/share/vchat-diary", isDirectory: true)
        guard let info = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true else { return nil }
        return root
    }

    /// Presence is only a hint. Never execute a script or read account settings
    /// to decide whether a daily export is valid.
    static func missingSourceHint(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: home.appendingPathComponent(".vchat/data/decrypted/message").path) {
            return "只发现 vchat 的历史副本，无法确认次日数据会更新。等待 vchat 发布带账号和时间的快照。"
        }
        if fm.fileExists(atPath: home.appendingPathComponent(".local/bin/vchat").path) ||
            fm.fileExists(atPath: home.appendingPathComponent(".vchat/data").path) {
            return "已发现 vchat，尚未发现可核对的聊天快照。请在来源更新后重新检查。"
        }
        guard fm.fileExists(atPath: home.appendingPathComponent(".codex/skills/wechat-diary/SKILL.md").path) else {
            return "没有找到按日导出。请先用已授权的来源工具生成昨天的导出。微信备份不能直接用于自动日记。"
        }
        guard fm.fileExists(atPath: home.appendingPathComponent(".config/wechat-diary/config.json").path) else {
            return "找到了微信日记技能，但未找到本机账号配置。仅安装技能不能读取微信。如果已有按日导出，可直接选择文件夹。"
        }
        return "找到了微信日记技能和配置，但还没有发现按日导出。请检查来源工具能否生成昨天的记录，或选择其他导出文件夹。"
    }

    static func initialRoot(in defaults: UserDefaults, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard !disconnected(in: defaults) else { return nil }
        if hasBinding(in: defaults) { return try? load(from: defaults)?.resolve() }
        return suggestedRoot(home: home)
    }

    static func inspect(root: URL, day: Date) throws -> Self {
        try inspect(root: root, day: day, published: false, localOnly: false)
    }

    static func inspectPublished(root: URL, day: Date, localOnly: Bool) throws -> Self {
        try inspect(root: root, day: day, published: true, localOnly: localOnly)
    }

    private static func inspect(root: URL, day: Date, published: Bool, localOnly: Bool) throws -> Self {
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        guard root.isFileURL, root.standardizedFileURL.path != "/",
              let info = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true else { throw Issue.invalidFolder }
        guard root.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) == nil,
              !root.lastPathComponent.hasPrefix("run-") else { throw Issue.noDailySource }
        let value: (fingerprint: String, count: Int)
        let stamp: Date?
        var unresolved = false
        var owner: String?
        if published {
            let check = try WeChatJournalSource.verifyPublication(day: day, control: root, pinned: nil)
            value = (check.fingerprint, check.day.messages.count)
            stamp = check.date
            unresolved = check.day.unresolvedGroups
            owner = check.day.ownerFingerprint
        } else {
            value = try WeChatJournalDailyExport.inspectSubscription(day: day, root: root)
            stamp = nil
        }
        guard let bookmark = try? root.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil,
                                                    relativeTo: nil) else { throw Issue.unavailable }
        return Self(bookmark: bookmark, fingerprint: value.fingerprint, folderName: root.lastPathComponent,
                    count: value.count, mode: published ? .publishedLocal : .dailyLocal,
                    unresolvedGroups: unresolved, ownerFingerprint: owner, publishedAt: stamp)
            .processing(onDevice: localOnly)
    }

    func matchesPublisher(account: String, daily: URL, snapshots: URL) -> Bool {
        guard fingerprint == account, let source = try? resolve() else { return false }
        return source.path == (published ? snapshots : daily).path
    }

    // Counts, publication dates and bookmarks can change between checks. Only
    // the same readable directory, format and identity can retain consent.
    func refersToSameSource(as other: Self) -> Bool {
        guard published == other.published, fingerprint == other.fingerprint,
              ownerFingerprint == other.ownerFingerprint,
              let here = try? resolve(), let there = try? other.resolve() else { return false }
        return here.standardizedFileURL.path == there.standardizedFileURL.path
    }

    private func resolve() throws -> URL {
        var stale = false
        guard let root = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
              !stale, root.isFileURL else { throw Issue.changed }
        return root
    }

    func read(day: Date) throws -> WeChatJournalSourceDay {
        let root = try resolve()
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        guard let info = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true,
              FileManager.default.isReadableFile(atPath: root.path) else { throw Issue.changed }
        var result: WeChatJournalSourceDay
        if published {
            result = try WeChatJournalSource.verifyPublication(day: day, control: root, pinned: fingerprint,
                                                               owner: ownerFingerprint).day
        } else {
            result = try WeChatJournalDailyExport.readSubscription(day: day, root: root, fingerprint: fingerprint)
        }
        result.localOnly = localOnly
        return result
    }

    func commit(to defaults: UserDefaults) throws {
        _ = try resolve()
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    static func load(from defaults: UserDefaults) throws -> Self? {
        guard defaults.object(forKey: key) != nil else { return nil }
        guard let bytes = defaults.data(forKey: key) else { throw Issue.changed }
        if bytes.isEmpty { return nil }
        guard let saved = try? JSONDecoder().decode(Self.self, from: bytes),
              saved.fingerprint.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              saved.published == (saved.publishedAt != nil), !saved.bookmark.isEmpty else { throw Issue.changed }
        return saved
    }

    // An explicit disconnect must not silently resume a previous source.
    static func clear(from defaults: UserDefaults) { defaults.set(Data(), forKey: key) }
    static func disconnected(in defaults: UserDefaults) -> Bool { defaults.data(forKey: key)?.isEmpty == true }
    static func hasBinding(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) != nil && !disconnected(in: defaults)
    }
    static func useOtherSelection(in defaults: UserDefaults) { defaults.removeObject(forKey: key) }
}
