#if CAPTURE_CLOUDKIT
import CloudKit
import Foundation

/// Private CloudKit transport for an app signed with the shared capture container.
actor CaptureCloud {
    private let container: CKContainer
    private let accountKey: String
    private let zone = CKRecordZone(zoneName: "SuishouInbox")
    private let recordType = "CaptureEntry"
    private let payloadKey = "payload"

    init(containerIdentifier: String) {
        container = CKContainer(identifier: containerIdentifier)
        accountKey = "SuishouInbox.cloudAccount." + containerIdentifier
    }

    func exchange(_ local: CaptureDocument) async throws -> CaptureDocument {
        let account = try await container.userRecordID().recordName
        if let existing = UserDefaults.standard.string(forKey: accountKey), existing != account {
            throw SyncError.accountChanged
        }
        UserDefaults.standard.set(account, forKey: accountKey)

        do {
            return try await reconcile(local)
        } catch {
            guard isConflict(error) else { throw error }
            return try await reconcile(local)
        }
    }

    private func reconcile(_ local: CaptureDocument) async throws -> CaptureDocument {
        let database = container.privateCloudDatabase
        let cloudRecords: [UUID: CKRecord]
        do {
            cloudRecords = try await records(in: database)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await database.save(zone)
            cloudRecords = try await records(in: database)
        }

        let decoder = JSONDecoder()
        var remote: [UUID: Entry] = [:]
        for (id, record) in cloudRecords {
            guard let data = record[payloadKey] as? Data else { throw SyncError.malformedRecord }
            let entry = try decoder.decode(Entry.self, from: data)
            guard entry.id == id else { throw SyncError.malformedRecord }
            remote[id] = entry
        }
        let entries = Self.mergedEntries(local, plus: remote)
        let encoder = JSONEncoder()
        var toSave: [CKRecord] = []
        for (id, entry) in entries where remote[id] != entry {
            let record = cloudRecords[id] ?? CKRecord(
                recordType: recordType, recordID: CKRecord.ID(recordName: id.uuidString, zoneID: zone.zoneID)
            )
            record[payloadKey] = try encoder.encode(entry) as NSData
            toSave.append(record)
        }

        let batchSize = 100
        for start in stride(from: 0, to: toSave.count, by: batchSize) {
            let batch = Array(toSave[start..<min(start + batchSize, toSave.count)])
            let result = try await database.modifyRecords(
                saving: batch, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true
            )
            for outcome in result.saveResults.values {
                _ = try outcome.get()
            }
        }
        return Self.document(from: entries)
    }

    private func records(in database: CKDatabase) async throws -> [UUID: CKRecord] {
        var result: [UUID: CKRecord] = [:]
        var token: CKServerChangeToken?
        while true {
            let page = try await database.recordZoneChanges(
                inZoneWith: zone.zoneID, since: token, desiredKeys: [payloadKey]
            )
            for (id, outcome) in page.modificationResultsByID {
                let record = try outcome.get().record
                if record.recordType == recordType, let identifier = UUID(uuidString: id.recordName) {
                    result[identifier] = record
                }
            }
            for deletion in page.deletions {
                if let identifier = UUID(uuidString: deletion.recordID.recordName) {
                    result.removeValue(forKey: identifier)
                }
            }
            if !page.moreComing { return result }
            token = page.changeToken
        }
    }

    private func isConflict(_ error: Error) -> Bool {
        guard let cloudError = error as? CKError else { return false }
        if cloudError.code == .serverRecordChanged { return true }
        return cloudError.partialErrorsByItemID?.values.contains { isConflict($0) } ?? false
    }

    nonisolated static func merge(_ local: CaptureDocument, with remote: CaptureDocument) -> CaptureDocument {
        document(from: mergedEntries(local, plus: mergedEntries(remote, plus: [:])))
    }

    private nonisolated static func mergedEntries(
        _ document: CaptureDocument, plus initial: [UUID: Entry]
    ) -> [UUID: Entry] {
        var entries = initial
        let local = document.records.map(Entry.capture) + document.deletions.map(Entry.deletion)
        for entry in local {
            if let current = entries[entry.id], !prefers(entry, over: current) { continue }
            entries[entry.id] = entry
        }
        return entries
    }

    private nonisolated static func prefers(_ incoming: Entry, over current: Entry) -> Bool {
        if incoming.updatedAt != current.updatedAt { return incoming.updatedAt > current.updatedAt }
        if incoming.isDeletion != current.isDeletion { return incoming.isDeletion }
        guard incoming != current else { return false }

        // A stable tie-break makes clocks with identical timestamps converge on every device.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let incomingData = try? encoder.encode(incoming), let currentData = try? encoder.encode(current)
        else { return false }
        return currentData.lexicographicallyPrecedes(incomingData)
    }

    private nonisolated static func document(from entries: [UUID: Entry]) -> CaptureDocument {
        var result = CaptureDocument()
        for key in entries.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            switch entries[key] {
            case .capture(let capture): result.records.append(capture)
            case .deletion(let deletion): result.deletions.append(deletion)
            case nil: break
            }
        }
        return result
    }

    private enum Entry: Codable, Equatable, Sendable {
        case capture(Capture)
        case deletion(CaptureDeletion)

        var id: UUID {
            switch self {
            case .capture(let capture): capture.id
            case .deletion(let deletion): deletion.id
            }
        }

        var updatedAt: Date {
            switch self {
            case .capture(let capture): capture.updatedAt
            case .deletion(let deletion): deletion.updatedAt
            }
        }

        var isDeletion: Bool {
            if case .deletion = self { return true }
            return false
        }
    }

    private enum SyncError: Error {
        case accountChanged
        case malformedRecord
    }
}
#endif
