import Foundation
import CloudKit

// Foreground pilot. Pull changes through CKSyncEngine with an explicit fetch
// barrier; push with conditional modifyRecords so attachment failures cannot
// publish dangling references. The durable local projection is the outbox.
actor PrivateCloud: CloudTransport, CKSyncEngineDelegate {
    private struct State: Codable {
        var token: CKSyncEngine.State.Serialization?
        var rows = [String: CloudRow]()
        var fields = [String: Data]()
    }
    private let container: CKContainer
    private let zone: CKRecordZone
    private var cache = State()
    private var replica: CloudReplica?
    private var engine: CKSyncEngine?
    private var failure: Error?
    private var blocked = false
    private(set) var stage = "检查 iCloud 账号"
    private var database: CKDatabase { container.privateCloudDatabase }

    init(trial: UUID) {
        container = CKContainer(identifier: "iCloud.com.neven.dotlist")
        zone = CKRecordZone(zoneName: "Pilot-" + trial.uuidString)
    }

    private func check(_ local: CloudReplica) async throws {
        guard !blocked, try await container.accountStatus() == .available else { throw CloudIdentityError.unavailable }
        let owner = try await container.userRecordID()
        guard !blocked else { throw CloudIdentityError.accountChanged }
        try CloudOwner.check(owner.recordName, in: local.folder)
    }

    private func save(_ local: CloudReplica) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(cache).write(to: local.folder.appendingPathComponent("index.plist"), options: .atomic)
    }

    func pull(_ local: CloudReplica) async throws {
        stage = "检查 iCloud 账号"
        try await check(local)
        guard replica == nil || replica?.folder == local.folder && replica?.writer == local.writer else {
            throw CloudIdentityError.invalidContainer
        }
        replica = local
        if engine == nil {
            let file = local.folder.appendingPathComponent("index.plist")
            if FileManager.default.fileExists(atPath: file.path) {
                cache = try PropertyListDecoder().decode(State.self, from: Data(contentsOf: file))
            } else {
                stage = "创建验证区域"
                _ = try await database.save(zone)
            }
            var config = CKSyncEngine.Configuration(database: database, stateSerialization: cache.token, delegate: self)
            config.automaticallySync = false
            engine = CKSyncEngine(config)
        }
        guard let current = engine else { throw CloudIdentityError.incomplete }
        failure = nil
        do {
            stage = "获取云端变更"
            try await current.fetchChanges(.init(scope: .zoneIDs([zone.zoneID])))
            if let failure { throw failure }
            try await check(local)
            try local.materialize(Array(cache.rows.values))
            try save(local)
        } catch {
            engine = nil
            cache = State()
            throw error
        }
    }

    private func remember(_ record: CKRecord, _ row: CloudRow) {
        let archive = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archive)
        archive.finishEncoding()
        cache.fields[row.name] = archive.encodedData
        cache.rows[row.name] = row
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard engine === syncEngine, let local = replica else { return }
        switch event {
        case .accountChange(let event):
            // The first fetch on a clean install reports signIn too. Only
            // accept the owner already established before creating the engine.
            if case .signIn(let current) = event.changeType,
               CloudOwner.matches(current.recordName, in: local.folder) { return }
            blocked = true
            failure = CloudIdentityError.accountChanged
        case .stateUpdate(let event):
            if failure == nil { cache.token = event.stateSerialization }
        case .fetchedDatabaseChanges(let event):
            if event.deletions.contains(where: { $0.zoneID == zone.zoneID }) {
                failure = CloudIdentityError.incomplete
                blocked = true
            }
        case .fetchedRecordZoneChanges(let event):
            do {
                for item in event.modifications where item.record.recordID.zoneID == zone.zoneID {
                    let row = try CloudRecordCodec.decode(item.record, zoneID: zone.zoneID, at: local)
                    remember(item.record, row)
                }
                for item in event.deletions where item.recordID.zoneID == zone.zoneID {
                    cache.rows[item.recordID.recordName] = nil
                    cache.fields[item.recordID.recordName] = nil
                }
            } catch { failure = error }
        case .didFetchRecordZoneChanges(let event):
            if let error = event.error { failure = error }
        default: break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? { nil }

    func push(_ local: CloudReplica) async throws {
        guard engine != nil, local.folder == replica?.folder, local.writer == replica?.writer else {
            throw CloudIdentityError.incomplete
        }
        try await check(local)
        stage = "上传变更"
        let rows = try local.outgoing()
        let changed = rows.values.filter { cache.rows[$0.name] != $0 }
        let removed = cache.rows.values.filter { $0.writer == local.writer && rows[$0.name] == nil }
        // Assets precede rows; obsolete assets follow tombstones. No zone-wide deletion.
        let groups = [changed.filter { $0.asset != nil },
                      changed.filter { $0.asset == nil && $0.key != "header" },
                      changed.filter { $0.key == "header" }]
        for group in groups {
            for offset in stride(from: 0, to: group.count, by: 25) {
                try await check(local)
                let temporary = local.folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let batch = group.dropFirst(offset).prefix(25)
                let records = try batch.map {
                    try CloudRecordCodec.encode($0, zoneID: zone.zoneID, fields: cache.fields[$0.name],
                                                local: local, temporary: temporary)
                }
                let result = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
                for (row, record) in zip(batch, records) {
                    guard let saved = try result.saveResults[record.recordID]?.get() else { throw CloudIdentityError.incomplete }
                    remember(saved, row)
                }
            }
        }
        for offset in stride(from: 0, to: removed.count, by: 100) {
            try await check(local)
            let ids = removed.dropFirst(offset).prefix(100).map { CKRecord.ID(recordName: $0.name, zoneID: zone.zoneID) }
            let result = try await database.modifyRecords(saving: [], deleting: ids, atomically: true)
            for id in ids {
                guard let _ = try result.deleteResults[id]?.get() else { throw CloudIdentityError.incomplete }
                cache.rows[id.recordName] = nil
                cache.fields[id.recordName] = nil
            }
        }
        try await check(local)
        if !changed.isEmpty || !removed.isEmpty { try save(local) }
    }
}

// Keep wire-format verification independent from authentication and network availability.
enum CloudRecordCodec {
    static func decode(_ record: CKRecord, zoneID: CKRecordZone.ID, at local: CloudReplica) throws -> CloudRow {
        guard record.recordType == "DotPart", record.recordID.zoneID == zoneID,
              let meta = record["body"] as? Data else { throw CaptureFolderError.badSnapshot }
        let bytes: Data
        if meta.isEmpty {
            guard let url = (record["blob"] as? CKAsset)?.fileURL else { throw CaptureFolderError.badAsset }
            bytes = try Data(contentsOf: url)
        } else { bytes = meta }
        let row = try JSONDecoder().decode(CloudRow.self, from: bytes)
        try row.validate()
        guard row.name == record.recordID.recordName else { throw CaptureFolderError.badSnapshot }
        if row.asset != nil {
            guard let url = (record["blob"] as? CKAsset)?.fileURL else { throw CaptureFolderError.badAsset }
            try local.install(row, source: url)
        }
        return row
    }

    static func encode(_ row: CloudRow, zoneID: CKRecordZone.ID, fields: Data?,
                       local: CloudReplica, temporary: URL) throws -> CKRecord {
        guard row.writer == local.writer else { throw CaptureFolderError.badSnapshot }
        try row.validate()
        let id = CKRecord.ID(recordName: row.name, zoneID: zoneID)
        let record: CKRecord
        if let data = fields {
            let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
            decoder.requiresSecureCoding = true
            defer { decoder.finishDecoding() }
            guard let old = CKRecord(coder: decoder), old.recordID == id else { throw CaptureFolderError.badSnapshot }
            record = old
        } else { record = CKRecord(recordType: "DotPart", recordID: id) }
        let bytes = try JSONEncoder().encode(row)
        if let digest = row.asset {
            let url = local.assets.appendingPathComponent(digest)
            guard CloudRow.digest(try Data(contentsOf: url, options: .mappedIfSafe)) == digest else {
                throw CaptureFolderError.badAsset
            }
            record["blob"] = CKAsset(fileURL: url)
            record["body"] = bytes
        } else if bytes.count > 64_000 {
            let url = temporary.appendingPathComponent(UUID().uuidString)
            try bytes.write(to: url, options: .atomic)
            record["blob"] = CKAsset(fileURL: url)
            record["body"] = Data()
        } else {
            record["body"] = bytes
            record["blob"] = nil
        }
        return record
    }
}
