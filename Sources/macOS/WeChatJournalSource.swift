import AppKit
import CryptoKit
import FlomoArchive
import SQLite3

struct WeChatJournalMessage: Hashable {
    let time: Date
    let chat: String
    let speaker: String
    let isSelf: Bool?
    let text: String
    var conversationID: String? = nil
    var isGroup = false
    var serverID: String? = nil
    var senderID: String? = nil
}

struct WeChatJournalSourceDay {
    let messages: [WeChatJournalMessage]
    let latest: Date?
    let coverage: String
    // A partial read can contribute to a diary while the day remains queued for a fresh source.
    var needsSourceRefresh = false
    var localOnly = false
    var unresolvedGroups = false
    var ownerFingerprint: String?
}

private enum JournalReadScope { case currentDatabase, published, historical, incomplete }

private struct JournalSourceError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum WeChatJournalSource {
    private static let bookmarkKey = "journal.wechat.exportFolderBookmark"
    private static let preferExportKey = "journal.wechat.preferExportFolder"
    // A stale bookmark must still be removable in Settings.
    static var hasExportFolder: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }
    static var exportIsPreferred: Bool {
        hasExportFolder && (UserDefaults.standard.bool(forKey: preferExportKey) || !WeChatJournalDatabaseSettings.hasSelectedSource)
    }

    static var currentSourceLabel: String {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { return "本机记录" }
        if WeChatSubscription.disconnected(in: .standard) { return "未连接" }
        if WeChatSubscription.hasBinding(in: .standard) {
            guard let saved = try? WeChatSubscription.load(from: .standard) else { return "请重新连接" }
            return saved.sourceName
        }
        if exportIsPreferred {
            guard let url = customFolderURL, FileManager.default.isReadableFile(atPath: url.path) else {
                return "所选来源文件夹不可用"
            }
            return url.lastPathComponent
        }
        if WeChatJournalDatabaseSettings.hasSelectedSource { return "所选微信数据库" }
        if UserDefaults.standard.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey) {
            return WeChatSubscription.publishedRoot() == nil ? "未连接" : "已发现 vchat，待确认"
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let control = home.appendingPathComponent(".vchat/data")
        if FileManager.default.fileExists(atPath: control.appendingPathComponent("vchat-snapshot.json").path) {
            return "自动 · 本机已发布的聊天快照"
        }
        if FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/share/vchat-diary").path) {
            return "自动 · 本机按日聊天导出"
        }
        if FileManager.default.fileExists(atPath: control.appendingPathComponent("decrypted/message").path) {
            return "自动 · 本机历史副本"
        }
        return "自动查找本机聊天导出"
    }

    static func preferSelectedDatabase() {
        UserDefaults.standard.removeObject(forKey: preferExportKey)
        WeChatSubscription.useOtherSelection(in: .standard)
    }
    static var customFolderURL: URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    @MainActor static func chooseFolder(onPublication: (URL) -> Void) -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = customFolderURL
        panel.prompt = "选择"
        panel.message = "选择按日期存放聊天记录的文件夹、已发布快照的目录，或微信聊天 JSON、JSONL 导出所在的文件夹。"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        if WeChatSubscription.hasPublication(url) {
            onPublication(url)
            return false
        }
        guard let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                    relativeTo: nil) else { return false }
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        UserDefaults.standard.set(true, forKey: preferExportKey)
        WeChatSubscription.useOtherSelection(in: .standard)
        return true
    }

    static func clearFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: preferExportKey)
    }

    static func load(day: Date) async throws -> WeChatJournalSourceDay {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { throw JournalSourceError("当前日记仅使用本机记录。") }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let live = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/WeChatJournal/live", isDirectory: true)
        let scheduledPin = JournalMaterialUpdater.scheduledPublisher
        let worker = Task.detached(priority: .utility) {
            if let saved = try WeChatSubscription.load(from: .standard) {
                if let scheduledPin {
                    guard let tool = try? JournalMaterialUpdater.Publisher.discover(), tool.approval == scheduledPin,
                          saved.matchesPublisher(account: tool.account, daily: tool.output, snapshots: tool.snapshots),
                          var verified = tool.verifiedDay(day) else {
                        throw JournalSourceError("微信素材已变化，请重新检查来源。")
                    }
                    verified.localOnly = saved.localOnly
                    return verified
                }
                return try saved.read(day: day)
            }
            if WeChatSubscription.disconnected(in: .standard) { throw WeChatSubscription.Issue.disabled }
            if exportIsPreferred {
                guard let selected = customFolderURL else { throw JournalSourceError("无法访问所选导出文件夹，请在「设置 → 连接器 → 微信」重新选择。") }
                return try readExport(day: day, folder: selected)
            }
            if WeChatJournalDatabaseSettings.hasSelectedSource {
                guard let databaseFolder = WeChatJournalDatabaseSettings.sourceURL else {
                    throw JournalSourceError("无法访问所选微信数据库目录，请在「设置 → 连接器 → 微信」重新选择。")
                }
                let access = databaseFolder.startAccessingSecurityScopedResource()
                defer { if access { databaseFolder.stopAccessingSecurityScopedResource() } }
                let prepared = try await WeChatJournalLocalDatabase.prepare(root: databaseFolder, day: day)
                try Task.checkCancellation()
                return try withExtendedLifetime(prepared) {
                    try readDatabase(day: day, root: prepared.root, ownUsername: prepared.ownUsername,
                                     coverage: prepared.coverage, currentDatabase: isCurrentDatabase(databaseFolder),
                                     allDatabasesRead: prepared.allDatabasesRead)
                }
            }
            guard !UserDefaults.standard.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey) else {
                throw JournalSourceError("请先在「设置 → 连接器 → 微信」确认来源。")
            }
            return try readAutomatic(day: day, home: home, live: live)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    static func readAutomatic(day: Date, home: URL, live: URL) throws -> WeChatJournalSourceDay {
        let control = home.appendingPathComponent(".vchat/data")
        let hasPointer = FileManager.default.fileExists(atPath: control.appendingPathComponent("vchat-snapshot.json").path)
        let dailyRoot = home.appendingPathComponent(".local/share/vchat-diary")
        let published: WeChatJournalSourceDay?
        do { published = hasPointer ? try readPublished(day: day, control: control) : nil }
        catch is CancellationError { throw CancellationError() }
        catch {
            if let daily = try WeChatJournalDailyExport.read(day: day, root: dailyRoot), !daily.needsSourceRefresh {
                return daily
            }
            throw error
        }
        if let published, !published.needsSourceRefresh { return published }
        if let daily = try WeChatJournalDailyExport.read(day: day, root: dailyRoot) {
            if let published, !published.messages.isEmpty, daily.needsSourceRefresh { return published }
            return daily
        }
        if let published { return published }
        if let legacy = try readPublished(day: day, control: control) { return legacy }
        return try read(day: day, live: live, exports: nil, snapshots: control)
    }

    private static func interval(for day: Date) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return DateInterval(start: start, end: end)
    }

    fileprivate static func dateText(_ day: Date, format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = format
        return f.string(from: day)
    }

    // A user-selected archive or a copy of db_storage can look identical to the original on disk.
    // Only a complete read of a current account under WeChat's own data directory settles a quiet day.
    private static func isCurrentDatabase(_ url: URL) -> Bool {
        let root = url.resolvingSymlinksInPath().standardizedFileURL
        let accounts = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")
            .resolvingSymlinksInPath().standardizedFileURL
        return root.lastPathComponent == "db_storage" && root.deletingLastPathComponent().deletingLastPathComponent().path == accounts.path
    }

    static func readDatabase(day: Date, root: URL, ownUsername: String?, coverage: String,
                             currentDatabase: Bool = false, allDatabasesRead: Bool = true) throws -> WeChatJournalSourceDay {
        var result = JournalSourcesAccumulator(interval: interval(for: day))
        try JournalSnapshot(root: root, ownUsername: ownUsername).append(to: &result, allowEmpty: currentDatabase && allDatabasesRead)
        let scope: JournalReadScope = allDatabasesRead ? (currentDatabase ? .currentDatabase : .historical) : .incomplete
        return try result.finish([coverage.isEmpty ? "所选微信数据库" : coverage], scope: scope)
    }

    static func readPublished(day: Date, control: URL) throws -> WeChatJournalSourceDay? {
        guard let snapshot = try JournalSnapshot.publication(control: control) else { return nil }
        return try readDatabase(day: day, root: snapshot.root, ownUsername: nil, coverage: snapshot.coverage,
                                allDatabasesRead: snapshot.allMessageShardsPublished)
    }

    /// Resolve the publication pointer again on each scheduled read. A bookmark
    /// to a particular generation would silently keep returning the first day.
    static func verifyPublication(day: Date, control: URL, pinned: String?, owner: String? = nil) throws
        -> (day: WeChatJournalSourceDay, fingerprint: String, date: Date) {
        let range = interval(for: day)
        guard let snapshot = try JournalSnapshot.publication(control: control),
              let publication = snapshot.publicationInfo else {
            throw JournalSourceError("未找到可核对账号和日期的 vchat 快照。单次历史副本不能确认每日更新。")
        }
        guard pinned == nil || publication.fingerprint == pinned else {
            throw JournalSourceError("vchat 来源账号已变化，已停止读取。请核对账号后重新连接。")
        }
        guard snapshot.allMessageShardsPublished else {
            throw JournalSourceError("vchat 的聊天数据尚未发布完整，稍后将重新检查。")
        }
        guard range.end <= Date(), publication.date >= range.end else {
            let stamp = dateText(publication.date, format: "M 月 d 日 HH:mm")
            throw JournalSourceError("vchat 最近更新于 \(stamp)，尚未覆盖所需日期。等待来源更新。")
        }
        var rows = JournalSourcesAccumulator(interval: range)
        try snapshot.append(to: &rows, allowEmpty: true, boundOwner: owner)
        try Task.checkCancellation()
        guard rows.skipped == 0 else {
            throw JournalSourceError("快照内有文字未能读出，暂不标记为完整。")
        }
        guard try JournalSnapshot.publication(control: control)?.publicationInfo == publication else {
            throw JournalSourceError("读取过程中 vchat 已更新，请稍后重新检查。")
        }
        var result = try rows.finish([snapshot.coverage, "已核对发布时刻，仅覆盖本机快照内的文本"], scope: .published)
        result.ownerFingerprint = rows.ownerFingerprint
        if result.messages.contains(where: { $0.isGroup }), rows.ownerFingerprint == nil {
            result.unresolvedGroups = true
            result.needsSourceRefresh = true
        }
        return (result, publication.fingerprint, publication.date)
    }

    static func readExport(day: Date, folder: URL) throws -> WeChatJournalSourceDay {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        if let snapshot = try readPublished(day: day, control: folder) { return snapshot }
        if let daily = try WeChatJournalDailyExport.read(day: day, root: folder) { return daily }
        var result = JournalSourcesAccumulator(interval: interval(for: day))
        try result.readDayFiles(in: folder, dayName: dateText(day, format: "yyyy-MM-dd"), includeExports: true)
        return try result.finish(["所选微信聊天导出"], scope: .historical)
    }

    static func read(day: Date, live: URL, exports: URL?, snapshots: URL, lostFolder: Bool = false) throws -> WeChatJournalSourceDay {
        let dayName = dateText(day, format: "yyyy-MM-dd")
        var result = JournalSourcesAccumulator(interval: interval(for: day))
        var notes: [String] = []
        if lostFolder { notes.append("导出文件夹不可用，请重新选择") }
        var errors: [String] = []
        if FileManager.default.fileExists(atPath: live.path) {
            do {
                try result.readDayFiles(in: live, dayName: dayName, includeExports: false)
                if !result.messages.isEmpty { notes.append("含微信窗口已采集的部分对话") }
            } catch is CancellationError { throw CancellationError() }
            catch { errors.append("微信窗口记录读取不完整") }
        }
        if let exports {
            let access = exports.startAccessingSecurityScopedResource()
            defer { if access { exports.stopAccessingSecurityScopedResource() } }
            do {
                try result.readDayFiles(in: exports, dayName: dayName, includeExports: true)
                notes.append("已读所选文件夹的聊天导出")
            } catch is CancellationError { throw CancellationError() }
            catch { errors.append("导出文件夹读取不完整，请检查文件及其访问权限") }
        }
        do {
            if let source = try JournalSnapshot.location(control: snapshots) {
                // The source is an already exported SQLite database. Never open the client store.
                try JournalSnapshot(root: source).append(to: &result)
                notes.append("含本机已有微信历史副本")
            }
        } catch is CancellationError { throw CancellationError() }
        catch { errors.append((error as? JournalSourceError)?.errorDescription ?? "微信明文历史副本读取不完整") }
        if result.messages.isEmpty, !errors.isEmpty { throw JournalSourceError(errors.joined(separator: "；")) }
        notes += errors
        return try result.finish(notes, scope: errors.isEmpty ? .historical : .incomplete)
    }
}

private enum JournalMessageIdentity: Hashable {
    case server(table: String, id: Int64)
    case local(table: String, sender: String, seconds: Int64, sequence: Int64, text: String)
}

private struct JournalSourcesAccumulator {
    let interval: DateInterval
    var messages: [WeChatJournalMessage] = []
    private var seenExports = Set<WeChatJournalMessage>()
    private var seenDatabaseRows = Set<JournalMessageIdentity>()
    var latest: Date?
    var skipped = 0
    var ownerFingerprint: String?

    init(interval: DateInterval) { self.interval = interval }

    func finish(_ coverage: [String], scope: JournalReadScope) throws -> WeChatJournalSourceDay {
        try Task.checkCancellation()
        var notes = coverage
        if skipped > 0 { notes.append("有 \(skipped) 条文本记录无法解析") }
        if notes.isEmpty { notes.append("尚无来源资料") }
        let needsRefresh: Bool
        switch scope {
        case .currentDatabase, .published: needsRefresh = false
        case .incomplete: needsRefresh = true
        case .historical: needsRefresh = latest.map { $0 < min(interval.end, Date.now) } ?? true
        }
        if let latest {
            let stamp = WeChatJournalSource.dateText(latest, format: "yyyy-MM-dd HH:mm:ss")
            if scope == .historical && latest < interval.start { notes.append("可读消息仅到 \(stamp)，未覆盖所选日期") }
            else { notes.append("最近可读消息 \(stamp)") }
        } else if scope == .published { notes.append("本机快照内没有可读消息") }
        else if scope == .currentDatabase { notes.append("已检查当前微信数据库，没有可读消息") }
        else { notes.append("此来源没有可核对时间的聊天消息") }
        let sorted = messages.sorted {
            if $0.time != $1.time { return $0.time < $1.time }
            if $0.chat != $1.chat { return $0.chat < $1.chat }
            if $0.speaker != $1.speaker { return $0.speaker < $1.speaker }
            return $0.text < $1.text
        }
        return WeChatJournalSourceDay(messages: sorted, latest: latest, coverage: notes.joined(separator: "；"),
                                      needsSourceRefresh: needsRefresh)
    }

    mutating func observe(_ date: Date) {
        guard date.timeIntervalSince1970 > 0, date <= Date().addingTimeInterval(300) else { return }
        if latest == nil || date > latest! { latest = date }
    }

    mutating func add(_ message: WeChatJournalMessage, identity: JournalMessageIdentity? = nil) {
        observe(message.time)
        guard message.time >= interval.start, message.time < interval.end,
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let identity {
            guard seenDatabaseRows.insert(identity).inserted, !seenExports.contains(message) else { return }
        } else {
            guard seenExports.insert(message).inserted else { return }
        }
        messages.append(message)
    }

    mutating func readDayFiles(in folder: URL, dayName: String, includeExports: Bool) throws {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                               options: [.skipsHiddenFiles])
        let dateFile = { (url: URL) in
            url.pathExtension.lowercased() == "jsonl" &&
                url.deletingPathExtension().lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
        }
        let permitted = try files.filter {
            let info = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return info.isRegularFile == true && info.isSymbolicLink != true
        }
        // Inspect the requested day and the newest nonempty ledger for data freshness.
        // Never count the file name or modification time as message evidence.
        let ledgers = permitted.filter(dateFile).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for file in ledgers {
            try Task.checkCancellation()
            let target = file.deletingPathExtension().lastPathComponent == dayName
            if !target, let latest, file.lastPathComponent < dayName + ".jsonl",
               latest >= interval.start { continue }
            let fileDate = String(file.lastPathComponent.prefix(10))
            if !target, let latest {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
                let c = cal.dateComponents([.year,.month,.day], from: latest)
                let newest = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
                if fileDate < newest { continue }
            }
            let input = try Data(contentsOf: file, options: .mappedIfSafe)
            for line in input.split(separator: 10) where !line.isEmpty {
                try Task.checkCancellation()
                guard let item = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
                else { if target { skipped += 1 }; continue }
                accept(item, defaultChat: nil, readContent: target)
            }
        }
        if includeExports {
            for file in permitted where file.pathExtension.lowercased() == "json" {
                try Task.checkCancellation()
                let attrs = try file.resourceValues(forKeys: [.fileSizeKey])
                guard (attrs.fileSize ?? 0) <= 128 * 1024 * 1024 else {
                    throw JournalSourceError("导出文件过大，请使用按天的 JSONL 导出。")
                }
                let input = try Data(contentsOf: file, options: .mappedIfSafe)
                guard let value = try? JSONSerialization.jsonObject(with: input),
                      let envelope = value as? [String: Any],
                      let list = envelope["messages"] as? [[String: Any]],
                      let chat = envelope["chat_name"] as? String ?? envelope["display_name"] as? String else { continue }
                for item in list { try Task.checkCancellation(); accept(item, defaultChat: chat, readContent: true) }
            }
        }
    }

    private mutating func accept(_ item: [String: Any], defaultChat: String?, readContent: Bool) {
        let stamp = item["create_time"] ?? item["time"]
        let time: Date?
        if let number = stamp as? NSNumber {
            time = Date(timeIntervalSince1970: number.doubleValue)
        } else if let string = stamp as? String {
            time = try? Date(string, strategy: .iso8601)
        } else { time = nil }
        guard let time else { if readContent { skipped += 1 }; return }
        observe(time)
        guard readContent, time >= interval.start, time < interval.end else { return }
        if let type = item["local_type"] as? Int, type != 1 { return }
        let chat = item["chat"] as? String ?? defaultChat
        guard let content = item["text"] as? String ?? item["content"] as? String,
              let chat, !chat.isEmpty else { skipped += 1; return }
        let speaker = item["speaker"] as? String ?? item["sender_name"] as? String ?? ""
        let isSelf = (item["isSelf"] as? Bool) ?? (defaultChat != nil && speaker == "me" ? true : nil)
        add(.init(time: time, chat: chat, speaker: speaker, isSelf: isSelf, text: content))
    }
}

private final class JournalDB {
    let db: OpaquePointer
    init(_ url: URL) throws {
        var opened: OpaquePointer?
        // Published exports can retain WAL mode in their header without their
        // sidecars. Opening these normally would try to create an empty -shm.
        let sidecars = ["-wal", "-shm", "-journal"]
        let sealed = !sidecars.contains { FileManager.default.fileExists(atPath: url.path + $0) }
        if FileManager.default.fileExists(atPath: url.path + "-wal"),
           !FileManager.default.fileExists(atPath: url.path + "-shm") {
            throw JournalSourceError("微信副本含有尚未合并的 WAL，但缺少对应的共享索引。请更新完整副本再试。")
        }
        var uri = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        uri.queryItems = sealed ? [URLQueryItem(name: "immutable", value: "1")] : nil
        let code = sqlite3_open_v2(uri.string!, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard code == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw JournalSourceError("微信明文副本不可读。")
        }
        db = opened
        sqlite3_busy_timeout(db, 1000)
    }
    deinit { sqlite3_close(db) }

    func rows(_ sql: String, bind: [Int64] = [], _ visit: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw JournalSourceError("微信明文副本格式未识别或正在更新。")
        }
        defer { sqlite3_finalize(statement) }
        for (i, value) in bind.enumerated() { sqlite3_bind_int64(statement, Int32(i+1), value) }
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try visit(statement)
            case SQLITE_DONE: return
            default: throw JournalSourceError("微信明文副本读取中断，请稍后重试。")
            }
        }
    }

    static func string(_ row: OpaquePointer, _ col: Int32) -> String? {
        guard sqlite3_column_type(row, col) != SQLITE_NULL, let p = sqlite3_column_text(row, col) else { return nil }
        return String(cString: p)
    }
}

private struct JournalSnapshot {
    struct Publication: Equatable {
        let generation: String
        let fingerprint: String
        let date: Date

        init?(_ info: NSDictionary, generation: String) {
            guard let source = info["source_identity"] as? [String: Any],
                  let verified = source["verified"] as? NSNumber,
                  CFGetTypeID(verified) == CFBooleanGetTypeID(), verified.boolValue,
                  source["snapshot_id"] as? String == generation,
                  let id = source["id"] as? String, !id.isEmpty, id.utf8.count <= 512,
                  !id.contains(where: { $0.isWhitespace || $0.isNewline }),
                  let stamp = info["created_at"] as? String else { return nil }
            let iso = ISO8601DateFormatter()
            iso.formatOptions.insert(.withFractionalSeconds)
            guard let date = iso.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp),
                  date <= Date.now.addingTimeInterval(300) else { return nil }
            self.generation = generation
            self.fingerprint = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
            self.date = date
        }
    }
    var publicationInfo: Publication?
    let root: URL
    var ownUsername: String? = nil
    var coverage = "本机已有的微信明文历史副本"
    var allMessageShardsPublished = true

    static func location(control: URL) throws -> URL? {
        try publication(control: control)?.root
    }

    static func publication(control: URL) throws -> JournalSnapshot? {
        let fm = FileManager.default
        let base = control.resolvingSymlinksInPath().standardizedFileURL
        let pointer = base.appendingPathComponent("vchat-snapshot.json")
        guard itemExists(pointer) else {
            if itemExists(base.appendingPathComponent("vchat-snapshot-managed.json")) {
                throw JournalSourceError("微信历史副本正在更新，请稍后重试。")
            }
            let legacy = base.appendingPathComponent("decrypted")
            guard fm.fileExists(atPath: legacy.appendingPathComponent("message").path) else { return nil }
            try verifyDatabaseFiles(root: legacy, outputs: nil)
            return JournalSnapshot(root: legacy)
        }

        let info = try metadata(pointer)
        guard let id = info["snapshot_id"] as? String, id.utf8.count == 32,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              info["output_relative"] as? String == id + "/decrypted",
              let recordedRoot = info["snapshot_root"] as? String, !recordedRoot.isEmpty,
              !recordedRoot.hasSuffix("/"), !recordedRoot.split(separator: "/").contains(".."),
              !recordedRoot.contains("\\"), !recordedRoot.contains("\0") else {
            throw JournalSourceError("微信快照发布清单中的位置无效。")
        }
        // Rebase a copied export on the selected directory. An absolute path from
        // another Mac must never redirect the reader outside the user's selection.
        let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        let defaultControl = home.appendingPathComponent(".vchat/data")
        let defaultStorage = home.appendingPathComponent(".local/share/vchat-snapshots")
        let pairedDefault = base.path == defaultControl.path &&
            recordedRoot.hasSuffix("/.local/share/vchat-snapshots")
        let container: URL
        if pairedDefault {
            container = defaultStorage
        } else if recordedRoot.hasPrefix(base.path + "/") {
            container = URL(fileURLWithPath: recordedRoot, isDirectory: true)
        } else if recordedRoot.hasPrefix("/") {
            container = base.appendingPathComponent((recordedRoot as NSString).lastPathComponent)
        } else {
            container = base.appendingPathComponent(recordedRoot)
        }
        let generation = container.appendingPathComponent(id).standardizedFileURL
        guard (pairedDefault || generation.path.hasPrefix(base.path + "/")),
              generation.resolvingSymlinksInPath().path == generation.path else {
            throw JournalSourceError("微信快照目录超出所选文件夹。")
        }
        let receipt = try metadata(generation.appendingPathComponent("receipt.json"))
        guard receipt.isEqual(info) else { throw JournalSourceError("微信快照的发布清单与完成凭证不一致。") }
        let root = generation.appendingPathComponent("decrypted")
        var snapshot = JournalSnapshot(root: root, coverage: "已发布的微信明文快照")
        if info["version"] == nil && info["outputs"] == nil && info["coverage"] == nil {
            try verifyDatabaseFiles(root: root, outputs: nil)
            snapshot.coverage += "；早期清单未记录消息分库的覆盖范围"
            snapshot.allMessageShardsPublished = false
            return snapshot
        }

        guard info["version"] as? Int == 1, let state = info["state"] as? String,
              ["complete", "partial"].contains(state),
              let sourceFiles = info["source_files"] as? [String: Any],
              let outputs = info["outputs"] as? [String: [Int64]],
              let coverage = info["coverage"] as? [String: Any],
              let succeeded = coverage["successful_databases"] as? Int, succeeded == outputs.count,
              let total = coverage["source_databases"] as? Int, total == sourceFiles.count,
              Set(outputs.keys).isSubset(of: Set(sourceFiles.keys)) else {
            throw JournalSourceError("微信快照的分库清单不完整或格式未识别。")
        }
        let expected = Set(sourceFiles.keys.filter(isMessageShard))
        let present = Set(outputs.keys.filter(isMessageShard))
        guard !expected.isEmpty else { throw JournalSourceError("发布清单中没有聊天消息分库。") }
        try verifyDatabaseFiles(root: root, outputs: outputs)
        snapshot.allMessageShardsPublished = expected == present
        snapshot.publicationInfo = Publication(info, generation: id)
        snapshot.coverage += "；聊天消息分库 \(present.count)/\(expected.count)"
        let missingOther = total - succeeded - (expected.count - present.count)
        if missingOther > 0 { snapshot.coverage += "；另有 \(missingOther) 个非聊天分库未包含" }
        if coverage["upstream_sync_complete"] as? Bool != true {
            snapshot.coverage += "；微信设备间同步进度未知"
        }
        return snapshot
    }

    private static func isMessageShard(_ path: String) -> Bool {
        path.range(of: #"^message/message_[0-9]+\.db$"#, options: .regularExpression) != nil
    }

    private static func itemExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) ||
            (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private static func metadata(_ file: URL) throws -> NSDictionary {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let size = values?.fileSize, size <= 8 * 1024 * 1024,
              let data = try? Data(contentsOf: file), data.count == size,
              let dictionary = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary else {
            throw JournalSourceError("微信快照发布清单或完成凭证不可读。")
        }
        return dictionary
    }

    private static func verifyDatabaseFiles(root: URL, outputs: [String: [Int64]]?) throws {
        let fm = FileManager.default
        let messages = root.appendingPathComponent("message")
        guard messages.resolvingSymlinksInPath().path == messages.path,
              let entries = try? fm.contentsOfDirectory(atPath: messages.path) else {
            throw JournalSourceError("微信快照的消息目录不可读。")
        }
        let shards = Set(entries.map { "message/" + $0 }.filter(isMessageShard))
        if let outputs, shards != Set(outputs.keys.filter(isMessageShard)) {
            throw JournalSourceError("微信快照的实际消息分库与完成凭证不一致。")
        }
        for path in shards.union(["session/session.db", "contact/contact.db"]) {
            let file = root.appendingPathComponent(path)
            let exists = itemExists(file)
            if let outputs, exists != (outputs[path] != nil) {
                throw JournalSourceError("微信快照的数据库文件与完成凭证不一致。")
            }
            guard exists else { continue }
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let entry = URL(fileURLWithPath: file.path + suffix)
                guard itemExists(entry) else { continue }
                let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard entry.resolvingSymlinksInPath().path == entry.path, values.isRegularFile == true,
                      values.isSymbolicLink != true else { throw JournalSourceError("微信快照包含异常的数据库路径。") }
                if suffix.isEmpty, let signature = outputs?[path] {
                    // Device/inode and change times change when an export is copied.
                    guard signature.count == 4, let size = values.fileSize, signature[1] == Int64(size) else {
                        throw JournalSourceError("微信快照的数据库大小与完成凭证不一致。")
                    }
                }
            }
        }
    }

    func append(to result: inout JournalSourcesAccumulator, allowEmpty: Bool = false, boundOwner: String? = nil) throws {
        let fm = FileManager.default
        let contactDB = root.appendingPathComponent("contact/contact.db")
        var names: [String: String] = [:], conversations: [String: String] = [:], knownIDs = Set<String>()
        let hex = Array("0123456789abcdef".utf8)
        func add(_ id: String) {
            guard knownIDs.insert(id).inserted else { return }
            let hash = Insecure.MD5.hash(data: Data(id.utf8)).flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }
            conversations["msg_" + String(decoding: hash, as: UTF8.self)] = id
        }
        if fm.fileExists(atPath: contactDB.path) {
            try JournalDB(contactDB).rows("SELECT username,nick_name,remark FROM contact") { row in
                guard let id = JournalDB.string(row, 0) else { return }
                names[id] = [JournalDB.string(row, 2), JournalDB.string(row, 1)].compactMap { $0 }.first { !$0.isEmpty }
                add(id)
            }
        }
        let sessionDB = root.appendingPathComponent("session/session.db")
        if fm.fileExists(atPath: sessionDB.path) {
            try JournalDB(sessionDB).rows("SELECT username FROM SessionTable") { row in
                if let id = JournalDB.string(row, 0), names[id] == nil { add(id) }
            }
        }
        let shards = try fm.contentsOfDirectory(at: root.appendingPathComponent("message"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.range(of: #"^message_\d+\.db$"#, options: .regularExpression) != nil }
        guard !shards.isEmpty else { throw JournalSourceError("微信历史副本缺少聊天消息。") }
        let range = [Int64(result.interval.start.timeIntervalSince1970), Int64(result.interval.end.timeIntervalSince1970)]
        var foundChats = false
        var directPeersBySender: [String: Set<String>] = [:]
        var unresolvedGroups: [(message: WeChatJournalMessage, sender: String, identity: JournalMessageIdentity)] = []
        for shard in shards {
            let database = try JournalDB(shard)
            try database.rows("BEGIN") { _ in }
            var senders: [Int64: String] = [:]
            try database.rows("SELECT rowid,user_name FROM Name2Id") { row in
                if let id = JournalDB.string(row, 1) {
                    senders[sqlite3_column_int64(row, 0)] = id
                    add(id)
                }
            }
            var tables: [String] = []
            try database.rows("SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Msg_*'") { row in
                if let t = JournalDB.string(row, 0), t.range(of: "^Msg_[a-f0-9A-F]{32}$", options: .regularExpression) != nil { tables.append(t) }
            }
            for table in tables {
                let tableKey = table.lowercased()
                let chatID = conversations[tableKey]
                if let chatID, chatID.hasPrefix("gh_") || chatID == "newsapp" || chatID == "brandsessionholder" { continue }
                foundChats = true
                var last: Int64 = 0
                try database.rows("SELECT max(create_time) FROM \(table)") { row in
                    if sqlite3_column_type(row, 0) == SQLITE_INTEGER {
                        last = sqlite3_column_int64(row, 0)
                        result.observe(Date(timeIntervalSince1970: Double(last)))
                    }
                }
                guard last >= range[0] else { continue }
                var columns = Set<String>()
                try database.rows("PRAGMA table_info(\(table))") { row in
                    if let column = JournalDB.string(row, 1) { columns.insert(column) }
                }
                let server = columns.contains("server_id") ? "server_id" : "0"
                let sequence = columns.contains("sort_seq") ? "sort_seq" : "0"
                let sql = """
                    SELECT create_time,real_sender_id,message_content,\(server),\(sequence) FROM \(table)
                    WHERE create_time>=? AND create_time<? AND local_type=1
                    """
                try database.rows(sql, bind: range) { row in
                    guard let body = decode(row: row, column: 2) else { result.skipped += 1; return }
                    var sender = senders[sqlite3_column_int64(row, 1)]
                    var cleaned = body
                    if let chatID, chatID.hasSuffix("@chatroom") {
                        // Some received group messages carry the actual sender at the start
                        // of the body and put the conversation itself in real_sender_id.
                        if let delimiter = body.range(of: ":\n"), delimiter.lowerBound != body.startIndex {
                            let prefix = String(body[..<delimiter.lowerBound])
                            if sender == prefix || ((sender == nil || sender == chatID) &&
                                (knownIDs.contains(prefix) || prefix == ownUsername)) {
                                sender = prefix
                                cleaned = String(body[delimiter.upperBound...])
                            }
                        }
                        if sender == chatID { sender = nil }
                    }
                    let knownPrivate = chatID != nil && chatID?.contains("@") == false && chatID != "filehelper"
                    if ownUsername == nil, knownPrivate, let chatID, let sender,
                       !sender.isEmpty, sender != chatID, !sender.contains("@"), !sender.hasPrefix("gh_") {
                        directPeersBySender[sender, default: []].insert(chatID)
                    }
                    let mine: Bool?
                    if let ownUsername, !ownUsername.isEmpty { mine = sender.map { $0 == ownUsername } }
                    else { mine = knownPrivate ? sender.map { $0 != chatID } : nil }
                    let name = chatID.flatMap { names[$0] } ?? chatID ?? ("未识别会话 " + String(table.suffix(6)))
                    let speaker = mine == true ? "我" : sender.flatMap { names[$0] } ?? sender ?? ""
                    let seconds = sqlite3_column_int64(row, 0)
                    let serverID = sqlite3_column_int64(row, 3)
                    let identity: JournalMessageIdentity = serverID != 0
                        ? .server(table: tableKey, id: serverID)
                        : .local(table: tableKey, sender: sender ?? "", seconds: seconds,
                                 sequence: sqlite3_column_int64(row, 4), text: cleaned)
                    let message = WeChatJournalMessage(time: Date(timeIntervalSince1970: Double(seconds)), chat: name,
                                                       speaker: speaker, isSelf: mine, text: cleaned,
                                                       conversationID: chatID, isGroup: chatID?.hasSuffix("@chatroom") == true,
                                                       serverID: serverID == 0 ? nil : String(serverID), senderID: sender)
                    if ownUsername == nil, message.isGroup, let sender {
                        unresolvedGroups.append((message, sender, identity))
                    } else {
                        result.add(message, identity: identity)
                    }
                }
            }
        }
        // The publisher's opaque source ID is not a WeChat user name. In an
        // ordinary two-person chat the other sender is the local account; require
        // the same sender in two separate private chats and no competing candidate.
        let candidate = directPeersBySender.count == 1 ? directPeersBySender.first : nil
        let inferredOwner = candidate.flatMap { $0.value.count >= 2 ? $0.key : nil }
        // Keep a source-scoped digest of the unambiguous sender from the approved
        // preview. Tomorrow may contain only group chats. Never infer by frequency.
        func senderHash(_ sender: String) -> String? {
            guard let publicationInfo else { return nil }
            return SHA256.hash(data: Data((publicationInfo.fingerprint + "\n" + sender).utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        let trusted = inferredOwner.flatMap(senderHash)
        if let boundOwner, directPeersBySender.keys.contains(where: { senderHash($0) != boundOwner }) {
            throw JournalSourceError("快照中的本人标识与连接时不一致，请重新核对微信来源。")
        }
        result.ownerFingerprint = trusted ?? boundOwner
        var owners = [String: Bool]()
        for (message, sender, identity) in unresolvedGroups {
            let mine: Bool
            if let inferredOwner { mine = inferredOwner == sender }
            else if let boundOwner {
                mine = owners[sender] ?? (senderHash(sender) == boundOwner)
                owners[sender] = mine
            } else { result.add(message, identity: identity); continue }
            let resolved = WeChatJournalMessage(time: message.time, chat: message.chat, speaker: mine ? "我" : message.speaker,
                                                isSelf: mine, text: message.text, conversationID: message.conversationID, isGroup: true,
                                                serverID: message.serverID, senderID: sender)
            result.add(resolved, identity: identity)
        }
        if !foundChats && !allowEmpty { throw JournalSourceError("微信历史副本没有可识别的会话。") }
    }

    private func decode(row: OpaquePointer, column: Int32) -> String? {
        guard let raw = sqlite3_column_blob(row, column) else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count > 0 else { return nil }
        let bytes = UnsafeRawBufferPointer(start: raw, count: count)
        if !bytes.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) {
            return String(bytes: bytes, encoding: .utf8)
        }
        #if WECHAT_ZSTD
        let limit = 1_048_576
        let frameSize = ZSTD_getFrameContentSize(raw, count)
        guard frameSize <= UInt64(limit) || frameSize == UInt64.max else { return nil }
        var data = Data(count: frameSize == UInt64.max ? limit : Int(frameSize))
        let decoded = data.withUnsafeMutableBytes { ZSTD_decompress($0.baseAddress, $0.count, raw, count) }
        guard ZSTD_isError(decoded) == 0, decoded <= limit else { return nil }
        return String(data: data.prefix(decoded), encoding: .utf8)
        #else
        return nil
        #endif
    }
}
