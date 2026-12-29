import Foundation
import CloudKit

// Pull changes through CKSyncEngine with an explicit fetch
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
    // Foreground checks are frequent. Keep the engine token and record fields
    // in the same atomic checkpoint, without rewriting the whole store on idle.
    private var checkpointPending = false
    private var lastCheckpoint = Date.distantPast
    private var replica: CloudReplica?
    private var engine: CKSyncEngine?
    private var failure: Error?
    private var blocked = false
    private var projectionDirty = true
    private var lastPublished: String?
    private let verified = CaptureExchangeCache()
    private var nextAttempt = Date.distantPast
    private var nextSubscriptionCheck = Date.distantPast
    private(set) var stage = "检查 iCloud 账号"
    private var database: CKDatabase { container.privateCloudDatabase }

    #if BRACKET_PUBLIC_CN
    private static let containerID = PublicEdition.cloudContainer
    #else
    private static let containerID = "iCloud.com.neven.dotlist"
    #endif
    static let subscriptionID = "Bracket-changes-v1"

    init() {
        container = CKContainer(identifier: Self.containerID)
        zone = CKRecordZone(zoneName: "Bracket-v1")
    }

    init(trial: UUID) {
        container = CKContainer(identifier: Self.containerID)
        zone = CKRecordZone(zoneName: "Pilot-" + trial.uuidString)
    }

    private func check(_ local: CloudReplica) async throws {
        guard !blocked else { throw CloudIdentityError.accountChanged }
        guard Date() >= nextAttempt else { throw CloudIdentityError.busy }
        guard try await container.accountStatus() == .available else { throw CloudIdentityError.unavailable }
        let owner = try await container.userRecordID()
        guard !blocked else { throw CloudIdentityError.accountChanged }
        try CloudOwner.check(owner.recordName, in: local.folder)
    }

    private func save(_ local: CloudReplica) throws {
        guard checkpointPending else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(cache).write(to: local.folder.appendingPathComponent("index.plist"), options: .atomic)
        checkpointPending = false
        lastCheckpoint = Date()
    }

    func pull(_ local: CloudReplica) async throws {
        do { try await receive(local) }
        catch { throw mapFailure(error) }
    }

    private func mapFailure(_ error: Error) -> Error {
        guard let problem = error as? CKError else { return error }
        if let delay = problem.retryAfterSeconds { nextAttempt = Date().addingTimeInterval(max(1, delay)) }
        switch problem.code {
        case .networkUnavailable, .networkFailure: return CloudIdentityError.offline
        case .notAuthenticated: return CloudIdentityError.unavailable
        case .quotaExceeded: return CloudIdentityError.quota
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: return CloudIdentityError.busy
        case .badContainer, .missingEntitlement, .permissionFailure: return CloudIdentityError.invalidContainer
        default: return error
        }
    }

    private func receive(_ local: CloudReplica) async throws {
        stage = "检查 iCloud 账号"
        if blocked {
            // A user who signs back in may resume, but never remove the owner pin.
            engine = nil
            blocked = false
        }
        try await check(local)
        guard replica == nil || replica?.folder == local.folder && replica?.writer == local.writer else {
            throw CloudIdentityError.invalidContainer
        }
        replica = local
        if engine == nil {
            projectionDirty = true
            lastPublished = nil
            let file = local.folder.appendingPathComponent("index.plist")
            if FileManager.default.fileExists(atPath: file.path) {
                cache = try PropertyListDecoder().decode(State.self, from: Data(contentsOf: file))
                lastCheckpoint = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            } else {
                stage = "连接私有同步区域"
                _ = try await database.save(zone)
                checkpointPending = true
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
            try await repairAssets(local)
            if projectionDirty {
                try local.materialize(Array(cache.rows.values))
                projectionDirty = false
            }
            try save(local)
            #if os(iOS) && DOT_CLOUD
            // iOS may delay a silent notification. Open/foreground polls
            // remain active, including when registration cannot be renewed.
            if Date() >= nextSubscriptionCheck {
                nextSubscriptionCheck = Date().addingTimeInterval(300)
                let token = CKRecordZoneSubscription(zoneID: zone.zoneID, subscriptionID: Self.subscriptionID)
                let info = CKSubscription.NotificationInfo()
                info.shouldSendContentAvailable = true
                token.notificationInfo = info
                if (try? await database.save(token)) != nil {
                    nextSubscriptionCheck = Date().addingTimeInterval(86_400)
                }
            }
            #endif
        } catch {
            engine = nil
            cache = State()
            checkpointPending = false
            throw error
        }
    }

    // A restored device may have its change token but no cached assets.
    // Re-fetch only the missing or damaged blobs, verifying their content
    // before replacing any file or exposing records to the editor.
    private func repairAssets(_ local: CloudReplica) async throws {
        let files = cache.rows.values.filter { $0.asset != nil }
        for row in files {
            guard let digest = row.asset else { continue }
            let url = local.assets.appendingPathComponent(digest)
            if (try? verified.digest(url) { CloudRow.digest(try Data(contentsOf: url, options: .mappedIfSafe)) }) == digest { continue }
            let id = CKRecord.ID(recordName: row.name, zoneID: zone.zoneID)
            let record = try await database.record(for: id)
            guard try CloudRecordCodec.decode(record, zoneID: zone.zoneID, at: local) == row else {
                throw CaptureFolderError.badAsset
            }
        }
    }

    private func remember(_ record: CKRecord, _ row: CloudRow) {
        let archive = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archive)
        archive.finishEncoding()
        checkpointPending = true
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
            if failure == nil {
                // CKSyncEngine can report a new token even on an empty fetch.
                // Keep it in memory. Every row mutation checkpoints immediately
                // with its token; an idle restart can safely replay empty pages.
                if cache.token == nil || abs(lastCheckpoint.timeIntervalSinceNow) >= 1_800 {
                    checkpointPending = true
                }
                cache.token = event.stateSerialization
            }
        case .fetchedDatabaseChanges(let event):
            if event.deletions.contains(where: { $0.zoneID == zone.zoneID }) {
                failure = CloudIdentityError.incomplete
                blocked = true
            }
        case .fetchedRecordZoneChanges(let event):
            do {
                for item in event.modifications where item.record.recordID.zoneID == zone.zoneID {
                    let row = try CloudRecordCodec.decode(item.record, zoneID: zone.zoneID, at: local)
                    if cache.rows[row.name] != row {
                        if row.writer == local.writer { lastPublished = nil }
                        else { projectionDirty = true }
                    }
                    remember(item.record, row)
                }
                for item in event.deletions where item.recordID.zoneID == zone.zoneID {
                    if let old = cache.rows[item.recordID.recordName] {
                        if old.writer == local.writer { lastPublished = nil }
                        else { projectionDirty = true }
                    }
                    checkpointPending = true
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
        do { try await publish(local) }
        catch { lastPublished = nil; throw mapFailure(error) }
    }

    private func publish(_ local: CloudReplica) async throws {
        guard engine != nil, local.folder == replica?.folder, local.writer == replica?.writer else {
            throw CloudIdentityError.incomplete
        }
        try await check(local)
        stage = "上传变更"
        let file = local.path(local.writer)
        let fingerprint = try verified.digest(file) { CloudRow.digest(try Data(contentsOf: file, options: .mappedIfSafe)) }
        if lastPublished == fingerprint { return }
        let rows = try local.outgoing()
        let changed = rows.values.filter { cache.rows[$0.name] != $0 }
        let removed = cache.rows.values.filter { $0.writer == local.writer && rows[$0.name] == nil }
        // Assets precede rows; obsolete assets follow tombstones. No zone-wide deletion.
        let groups = [changed.filter { $0.asset != nil },
                      changed.filter { $0.asset == nil && $0.key != "header" && !$0.key.hasPrefix("removed.") },
                      changed.filter { $0.key.hasPrefix("removed.") },
                      changed.filter { $0.key == "header" }]
        for group in groups {
            for batch in CloudRecordCodec.batches(group) {
                try await check(local)
                let temporary = local.folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: temporary) }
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
                checkpointPending = true
                cache.rows[id.recordName] = nil
                cache.fields[id.recordName] = nil
            }
        }
        try await check(local)
        if !changed.isEmpty || !removed.isEmpty { try save(local) }
        lastPublished = fingerprint
    }
}

// Keep wire-format verification independent from authentication and network availability.
enum CloudRecordCodec {
    // Bound both the number of operations and the approximate inline payload.
    // A failed request is retried after the next fetch, without resending
    // already acknowledged records. Metadata is always committed last.
    static func batches(_ rows: [CloudRow]) -> [[CloudRow]] {
        var result = [[CloudRow]]()
        var current = [CloudRow]()
        var size = 0
        for row in rows.sorted(by: { $0.name < $1.name }) {
            let cost = row.asset != nil || row.body.count > 47_000 ? 120_000 : row.body.count * 2 + 1_024
            if current.count >= 160 || size + cost > 960_000 {
                result.append(current)
                current = []
                size = 0
            }
            current.append(row)
            size += cost
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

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
