import Foundation
import CryptoKit

/// Transport contract. Each writer owns its rows, so racing devices cannot
/// overwrite a branch before CaptureDocument.integrating has seen both.
struct CloudRow: Codable, Equatable, Sendable {
    let writer: UUID
    let key: String
    let body: Data
    var name: String { writer.uuidString + "." + key }
    var asset: String? { key.hasPrefix("asset.") ? String(key.dropFirst(6)) : nil }

    // A Set or UUID-keyed dictionary in the header can encode in different
    // orders after restarting. Don't upload another revision for that alone.
    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.writer == rhs.writer, lhs.key == rhs.key else { return false }
        if lhs.body == rhs.body { return true }
        guard lhs.key == "header",
              let a = try? JSONDecoder().decode(CaptureSyncSnapshot.self, from: lhs.body),
              let b = try? JSONDecoder().decode(CaptureSyncSnapshot.self, from: rhs.body) else { return false }
        return a == b
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func deletionBucket(_ id: UUID) -> String {
        "removed." + id.uuidString.prefix(1)
    }

    func validate() throws {
        guard !key.contains("/"), key.utf8.count < 150 else { throw CaptureFolderError.badSnapshot }
        if let asset {
            guard asset.count == 64, asset.allSatisfy(\.isHexDigit), body.isEmpty else { throw CaptureFolderError.badAsset }
        } else if key == "header" {
            let s = try JSONDecoder().decode(CaptureSyncSnapshot.self, from: body)
            try s.validate()
            guard s.document == CaptureDocument() else { throw CaptureFolderError.badSnapshot }
        } else if key.hasPrefix("removed.") {
            let d = try JSONDecoder().decode(CaptureDocument.self, from: body)
            guard d.recentDeletions == nil, d.records.isEmpty, !d.deletions.isEmpty,
                  d.deletions.allSatisfy({ Self.deletionBucket($0.id) == key }),
                  Set(d.deletions.map(\.id)).count == d.deletions.count else { throw CaptureFolderError.badSnapshot }
        } else if key.hasPrefix("day.") {
            _ = try JSONDecoder().decode([CaptureBrowseCatalog.DiaryLine].self, from: body)
        } else {
            let d = try JSONDecoder().decode(CaptureDocument.self, from: body)
            guard d.recentDeletions == nil, d.records.count + d.deletions.count == 1,
                  let id = d.records.first?.id ?? d.deletions.first?.id, key == "item." + id.uuidString
            else { throw CaptureFolderError.badSnapshot }
        }
    }
}

struct CloudReplica: Sendable {
    let folder: URL
    let writer: UUID
    static func account(in directory: URL, writer: UUID) -> Self {
        Self(folder: directory.appendingPathComponent("CloudKit-v1", isDirectory: true), writer: writer)
    }

    var root: URL { CaptureFolderExchange.snapshotDirectory(in: folder) }
    var assets: URL { root.appendingPathComponent("附件", isDirectory: true) }

    func path(_ id: UUID) -> URL { root.appendingPathComponent("records-" + id.uuidString + ".json") }

    // The projection is local only. No snapshot, local file path, original
    // transcript audio, recent trash, raw diary source or credentials are uploaded.
    func outgoing() throws -> [String: CloudRow] {
        let input = try JSONDecoder().decode(CaptureSyncSnapshot.self, from: Data(contentsOf: path(writer)))
        try input.validate()
        var catalog = input.browseCatalog
        var rows = [String: CloudRow]()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func add<T: Encodable>(_ key: String, _ value: T) throws {
            let row = CloudRow(writer: writer, key: key, body: try encoder.encode(value))
            rows[row.name] = row
        }
        func include(_ file: URL) throws {
            guard file.scheme == "suishou-file", let digest = file.host else { throw CaptureFolderError.badAsset }
            let row = CloudRow(writer: writer, key: "asset." + digest, body: Data())
            try row.validate()
            guard FileManager.default.fileExists(atPath: assets.appendingPathComponent(digest).path)
            else { throw CaptureFolderError.badAsset }
            rows[row.name] = row
        }
        for value in input.document.records {
            if case .files(let files) = value.attachment { try files.forEach(include) }
            try value.feishuMedia?.items.compactMap(\.localURL).forEach(include)
            try add("item." + value.id.uuidString, CaptureDocument(records: [value]))
        }
        // Deleted IDs include a timestamp and origin only. Stable shards keep
        // thousands of historical removals out of the per-record write path.
        let deleted = Dictionary(grouping: input.document.deletions, by: { CloudRow.deletionBucket($0.id) })
        for (key, values) in deleted {
            try add(key, CaptureDocument(deletions: values.sorted { $0.id < $1.id }))
        }
        if let rev = catalog {
            var c = rev.catalog
            for (day, lines) in c.diary ?? [:] { try add("day." + day, lines) }
            c.diary = nil
            c.calendarIssue = nil
            catalog = .init(catalog: c, updatedAt: rev.updatedAt)
        }
        var header = CaptureSyncSnapshot(CaptureDocument(), browseCatalog: catalog)
        header.sidebarOrders = input.sidebarOrders
        header.sidebarAdditions = input.sidebarAdditions
        header.calendarChoice = input.calendarChoice
        header.diaryAdditions = input.diaryAdditions
        header.editParents = input.editParents
        header.probe = input.probe
        header.probeReplies = input.probeReplies?.sorted()
        header.phoneAlerts = input.phoneAlerts
        header.recordingPresence = input.recordingPresence
        try add("header", header)
        return rows
    }

    func materialize(_ rows: [CloudRow]) throws {
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        for (peer, group) in Dictionary(grouping: rows.filter { $0.writer != writer }, by: \.writer) {
            // A writer publishes assets first and its initial header last.
            guard let head = group.first(where: { $0.key == "header" }) else { continue }
            let header = try decoder.decode(CaptureSyncSnapshot.self, from: head.body)
            var catalog = header.browseCatalog
            var days = [String: [CaptureBrowseCatalog.DiaryLine]]()
            var doc = CaptureDocument()
            for row in group.sorted(by: { $0.key < $1.key }) {
                try row.validate()
                if row.key.hasPrefix("item.") || row.key.hasPrefix("removed.") {
                    let item = try decoder.decode(CaptureDocument.self, from: row.body)
                    doc.records += item.records
                    doc.deletions += item.deletions
                } else if row.key.hasPrefix("day.") {
                    days[String(row.key.dropFirst(4))] = try decoder.decode([CaptureBrowseCatalog.DiaryLine].self, from: row.body)
                }
            }
            if let rev = catalog, !days.isEmpty {
                var c = rev.catalog
                c.diary = days
                catalog = .init(catalog: c, updatedAt: rev.updatedAt)
            }
            // When a batch is interrupted a removal and its old record
            // can coexist. Use the same last-edit/delete rules as the store.
            doc = try CaptureDocument.reconcile([doc])
            var copy = CaptureSyncSnapshot(doc, browseCatalog: catalog)
            copy.sidebarOrders = header.sidebarOrders
            copy.sidebarAdditions = header.sidebarAdditions
            copy.calendarChoice = header.calendarChoice
            copy.diaryAdditions = header.diaryAdditions
            copy.probe = header.probe
            copy.probeReplies = header.probeReplies
            copy.editParents = header.editParents
            copy.phoneAlerts = header.phoneAlerts
            copy.recordingPresence = header.recordingPresence
            try copy.validate()
            let target = path(peer)
            // A peer projection is reproducible. Repair a truncated cache only
            // after validating the replacement. Never touch our own outbox.
            if let data = try? Data(contentsOf: target),
               (try? decoder.decode(CaptureSyncSnapshot.self, from: data)) == copy { continue }
            try JSONEncoder().encode(copy).write(to: target, options: .atomic)
        }
    }

    func install(_ row: CloudRow, source: URL) throws {
        try row.validate()
        guard let digest = row.asset else { throw CaptureFolderError.badAsset }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard CloudRow.digest(data) == digest else { throw CaptureFolderError.badAsset }
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let target = assets.appendingPathComponent(digest)
        if let existing = try? Data(contentsOf: target, options: .mappedIfSafe), existing == data { return }
        try data.write(to: target, options: .atomic)
    }
}

protocol CloudTransport: Sendable {
    func pull(_ replica: CloudReplica) async throws
    func push(_ replica: CloudReplica) async throws
}

enum CloudIdentityError: String, LocalizedError {
    case unavailable, accountChanged, invalidContainer, incomplete, offline, busy, quota, damaged
    var errorDescription: String? {
        switch self {
        case .unavailable: return "请在系统设置中登录 iCloud 并允许括号清单使用 iCloud。"
        case .accountChanged: return "iCloud 账号已更换。为避免合并不同账号的内容，请切回原账号。"
        case .invalidContainer: return "当前版本无法连接 iCloud，请检查应用签名和权限。"
        case .incomplete: return "iCloud 暂未完成同步，记录已保留在本机。"
        case .offline: return "暂时无法连接 iCloud，联网后会继续同步。"
        case .busy: return "iCloud 正忙，稍后会自动重试。"
        case .quota: return "iCloud 空间不足，腾出空间后请重试。"
        case .damaged: return "同步数据未通过校验，已保留本机内容，请重试。"
        }
    }
}

struct CloudOwner {
    static func matches(_ name: String, in directory: URL) -> Bool {
        guard !name.isEmpty, let data = try? Data(contentsOf: directory.appendingPathComponent("owner"))
        else { return false }
        return data == Data(CloudRow.digest(Data(name.utf8)).utf8)
    }

    // Never rebind a local store to a different signed-in account.
    static func check(_ name: String, in directory: URL) throws {
        guard !name.isEmpty else { throw CloudIdentityError.unavailable }
        let owner = Data(CloudRow.digest(Data(name.utf8)).utf8)
        let path = directory.appendingPathComponent("owner")
        if FileManager.default.fileExists(atPath: path.path) {
            guard try Data(contentsOf: path) == owner else { throw CloudIdentityError.accountChanged }
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try owner.write(to: path, options: .withoutOverwriting)
        }
    }
}
