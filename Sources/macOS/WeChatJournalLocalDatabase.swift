import CryptoKit
import Darwin
import Foundation

struct WeChatDatabaseFailure: LocalizedError {
    var errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

final class WeChatPreparedDatabase {
    let root: URL
    let coverage: String
    let allDatabasesRead: Bool
    let ownUsername: String?
    fileprivate init(root: URL, coverage: String, allDatabasesRead: Bool, ownUsername: String?) {
        self.root = root
        self.coverage = coverage
        self.allDatabasesRead = allDatabasesRead
        self.ownUsername = ownUsername
    }
    // This view holds hardlinks to one consistent version of each readable shard.
    // Replacing a cached shard for the next read cannot change an existing view.
    deinit { try? FileManager.default.removeItem(at: root) }
}

enum WeChatJournalLocalDatabase {
    typealias Credential = (String, URL) throws -> String?
    private static let manager = FileManager.default
    private static var appCache: URL {
        manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/WeChatJournal/DatabaseCache", isDirectory: true)
    }

    private static func area(for root: URL, in cache: URL) -> URL {
        let hash = SHA256.hash(data: Data(root.resolvingSymlinksInPath().standardizedFileURL.path.utf8))
        return cache.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    static func discardCache(for root: URL) async {
        await Task.detached(priority: .utility) {
            let folder = area(for: root, in: appCache)
            let fd = open(folder.appendingPathComponent("snapshot.lock").path, O_RDWR | O_NOFOLLOW)
            guard fd >= 0 else { return }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { return }
            defer { flock(fd, LOCK_UN) }
            for name in ["current", "files.json"] {
                try? manager.removeItem(at: folder.appendingPathComponent(name))
            }
        }.value
    }

    private static let sqliteHeader = Data("SQLite format 3\0".utf8)

    static func prepare(root: URL, day: Date) async throws -> WeChatPreparedDatabase {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/journal-sqlcipher")
        return try await prepare(root: root, cache: appCache, helper: helper, revision: { try WeChatJournalDatabaseSettings.revision(for: root) },
                                 credential: { try WeChatJournalDatabaseSettings.credential(for: $0, root: $1) })
    }

    private struct FileStamp: Codable, Equatable {
        let device: Int32
        let inode: UInt64
        let bytes: Int64
        let modified: Int
        let fraction: Int
        let changed: Int
        let changedFraction: Int

        init?(_ url: URL) {
            var value = stat()
            guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { return nil }
            device = value.st_dev
            inode = value.st_ino
            bytes = value.st_size
            modified = value.st_mtimespec.tv_sec
            fraction = value.st_mtimespec.tv_nsec
            changed = value.st_ctimespec.tv_sec
            changedFraction = value.st_ctimespec.tv_nsec
        }
    }

    private struct Stamp: Codable, Equatable {
        let file: FileStamp
        let wal: FileStamp?
        let rollback: FileStamp?
        init?(_ url: URL) {
            guard let db = FileStamp(url) else { return nil }
            file = db
            wal = FileStamp(URL(fileURLWithPath: url.path + "-wal"))
            rollback = FileStamp(URL(fileURLWithPath: url.path + "-journal"))
        }
    }

    private struct Manifest: Codable {
        let revision: String
        let files: [String: Stamp]
    }

    static func prepare(root selected: URL, cache: URL, helper: URL, revision: @escaping () throws -> String,
                        credential: @escaping Credential) async throws -> WeChatPreparedDatabase {
        let worker = Task.detached(priority: .utility) {
            try buildView(root: selected, cache: cache, helper: helper, revision: revision, credential: credential)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func createPrivateFolder(_ url: URL) throws {
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func buildView(root selected: URL, cache: URL, helper: URL, revision: () throws -> String,
                                  credential: Credential) throws -> WeChatPreparedDatabase {
        let access = selected.startAccessingSecurityScopedResource()
        defer { if access { selected.stopAccessingSecurityScopedResource() } }
        let chosen = selected.resolvingSymlinksInPath().standardizedFileURL
        let root = [chosen, chosen.appendingPathComponent("db_storage"), chosen.appendingPathComponent("decrypted")]
            .first { manager.fileExists(atPath: $0.appendingPathComponent("message").path) }
        guard let root else { throw WeChatDatabaseFailure("请重新选择含 message 目录的微信数据库文件夹。") }
        let messageDir = root.appendingPathComponent("message")
        let messageNames = try manager.contentsOfDirectory(atPath: messageDir.path).filter {
            $0.range(of: #"^message_[0-9]+\.db$"#, options: .regularExpression) != nil
        }.sorted()
        guard !messageNames.isEmpty else { throw WeChatDatabaseFailure("所选目录中没有微信消息分库。") }
        let area = area(for: root, in: cache)
        try createPrivateFolder(area)

        // Both the menu app and a concurrent refresh may hold the same source. Serialize
        // metadata and snapshot publication across processes, without locking WeChat.
        let lock = open(area.appendingPathComponent("snapshot.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw WeChatDatabaseFailure("无法打开日记本地缓存。") }
        defer { close(lock) }
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw WeChatDatabaseFailure("无法锁定日记本地缓存。") }
            try Task.checkCancellation()
            Thread.sleep(forTimeInterval: 0.05)
        }
        defer { flock(lock, LOCK_UN) }
        let grantVersion = try revision()
        let manifestURL = area.appendingPathComponent("files.json")
        var known: [String: Stamp] = [:]
        if let data = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.revision == grantVersion {
            known = manifest.files
        }
        let view = area.appendingPathComponent("read-" + UUID().uuidString, isDirectory: true)
        try createPrivateFolder(view)
        var keepView = false
        defer { if !keepView { try? manager.removeItem(at: view) } }
        let indexFiles = ["contact/contact.db", "session/session.db"].filter { manager.fileExists(atPath: root.appendingPathComponent($0).path) }
        var failed: [String] = []
        var firstError: String?
        var seen = 0
        var refreshed = 0
        for relative in indexFiles + messageNames.map({ "message/" + $0 }) {
            try Task.checkCancellation()
            let source = root.appendingPathComponent(relative)
            let cached = area.appendingPathComponent("current/" + relative)
            let destination = view.appendingPathComponent(relative)
            do {
                guard source.resolvingSymlinksInPath().standardizedFileURL.path == source.standardizedFileURL.path,
                      let start = Stamp(source) else { throw WeChatDatabaseFailure("源文件已更换或无法读取。") }
                if known[relative] != start || !manager.fileExists(atPath: cached.path) {
                    try createPrivateFolder(cached.deletingLastPathComponent())
                    let pending = cached.deletingLastPathComponent().appendingPathComponent("tmp-" + UUID().uuidString)
                    defer { try? manager.removeItem(at: pending) }
                    let handle = try FileHandle(forReadingFrom: source)
                    let header: Data?
                    do { header = try handle.read(upToCount: sqliteHeader.count); try handle.close() }
                    catch { try? handle.close(); throw error }
                    let isEncrypted = header != sqliteHeader
                    let unlock = isEncrypted ? try credential(relative, selected) : nil
                    if isEncrypted, unlock?.isEmpty != false {
                        throw WeChatDatabaseFailure("缺少所选数据库的解锁资料，请在「微信数据库」中重新选择来源。")
                    }
                    try export(source, into: pending, helper: helper, unlock: unlock)
                    try Task.checkCancellation()
                    guard chmod(pending.path, 0o600) == 0, rename(pending.path, cached.path) == 0 else {
                        throw WeChatDatabaseFailure("未能保存新的可读副本，请检查可用空间。")
                    }
                    // A SQLite read transaction is consistent even if new WAL frames
                    // arrive meanwhile. In that case force a refresh on the next read.
                    known[relative] = start == Stamp(source) ? start : nil
                    refreshed += 1
                }
                try createPrivateFolder(destination.deletingLastPathComponent())
                try manager.linkItem(at: cached, to: destination)
                if relative.hasPrefix("message/") { seen += 1 }
            } catch is CancellationError { throw CancellationError() }
            catch {
                failed.append(source.lastPathComponent)
                if firstError == nil { firstError = error.localizedDescription }
            }
        }
        guard try revision() == grantVersion else { throw WeChatDatabaseFailure("读取时数据库授权发生变化，请重新生成。") }
        try JSONEncoder().encode(Manifest(revision: grantVersion, files: known)).write(to: manifestURL, options: .atomic)
        guard seen > 0 else {
            throw WeChatDatabaseFailure("未读到所选微信数据库的消息。\(firstError ?? "")")
        }
        let note = "本次读取 \(seen)/\(messageNames.count) 个消息分库，更新 \(refreshed) 个数据库文件"
            + (failed.isEmpty ? "" : "；未读取：" + failed.joined(separator: "、") + "。"
               + (firstError ?? "") + " 本日记录可能不完整。")
        var own: String?
        if root.lastPathComponent == "db_storage" {
            let account = root.deletingLastPathComponent().lastPathComponent
            // Account folders append a short device suffix; avoid guessing for other names.
            if let match = account.range(of: #"^wxid_[A-Za-z0-9]+(?=_[A-Fa-f0-9]{4}$|$)"#, options: .regularExpression) {
                own = String(account[match])
            }
        }
        keepView = true
        return WeChatPreparedDatabase(root: view, coverage: note, allDatabasesRead: failed.isEmpty, ownUsername: own)
    }

    private static func export(_ db: URL, into output: URL, helper: URL, unlock: String?) throws {
        guard manager.isExecutableFile(atPath: helper.path) else { throw WeChatDatabaseFailure("本机版本缺少 SQLCipher 读取组件。") }
        let process = Process()
        process.executableURL = helper
        process.arguments = [db.path, output.path]
        let input = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.environment = [:]
        try process.run()
        do {
            if let unlock { try input.fileHandleForWriting.write(contentsOf: Data(unlock.utf8)) }
            try input.fileHandleForWriting.close()
            while process.isRunning {
                try Task.checkCancellation()
                Thread.sleep(forTimeInterval: 0.05)
            }
        } catch {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        guard process.terminationStatus == 0 else {
            let reason = String(decoding: errors.fileHandleForReading.readDataToEndOfFile().prefix(220), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw WeChatDatabaseFailure(reason.isEmpty ? "数据库解锁或校验失败。" : reason)
        }
    }
}
