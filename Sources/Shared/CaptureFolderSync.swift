import Combine
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

extension CaptureDocument {
    /// Only compare divergent descendants of our last successful snapshot. Keep
    /// the existing tombstone, origin and filing rules of reconcile(_:).
    static func integrating(_ local: CaptureDocument, with remote: CaptureDocument,
                            since base: CaptureDocument?) throws -> CaptureDocument {
        if local == remote { return remote }
        var result = try reconcile([remote, local])
        guard let base, !local.records.isEmpty, base.records != local.records else { return result }
        let originals = Dictionary(base.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = local.records.filter { item in
            guard let old = originals[item.id] else { return false }
            return item.updatedAt > old.updatedAt
        }
        guard !changed.isEmpty else { return result }
        let peers = Dictionary(remote.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let positions = Dictionary(uniqueKeysWithValues: result.records.indices.map { (result.records[$0].id, $0) })
        for item in changed {
            guard let old = originals[item.id], let peer = peers[item.id], peer.updatedAt > old.updatedAt,
                  let index = positions[item.id], peer != item,
                  old.category == item.category, old.category == peer.category else { continue }
            let winner = result.records[index]
            var branch = item
            branch.topicAssignment = winner.topicAssignment
            branch.origin = winner.origin
            let other = branch == winner ? peer : item
            let revision = winner.updatedAt.addingTimeInterval(0.001)
            if var combined = CaptureEdits.combine(base: old, local: other, remote: winner) {
                guard combined != winner else { continue }
                combined.updatedAt = revision
                result.records[index] = combined
            } else {
                // Keep scheduling conflicts under the existing revision policy.
                // Rescue divergent user content exactly once, even on replay.
                func content(_ value: Capture) -> [String] {
                    if value.category == .idea { return [value.unifiedNoteText] }
                    return [value.text, value.noteTitle ?? "", value.taskMarkdown ?? "", value.noteBody, value.link?.absoluteString ?? ""]
                }
                guard (content(other) != content(old) && content(other) != content(winner)) ||
                        (other.attachment != old.attachment && other.attachment != winner.attachment) else { continue }
                let key = "edit-copy/\(item.id)/\(other.updatedAt.timeIntervalSinceReferenceDate.bitPattern)/\(winner.updatedAt.timeIntervalSinceReferenceDate.bitPattern)"
                let id = SHA256.hash(data: Data(key.utf8)).withUnsafeBytes {
                    UUID(uuid: $0.loadUnaligned(as: uuid_t.self))
                }
                guard positions[id] == nil, !result.deletions.contains(where: { $0.id == id }) else { continue }
                result.records.append(CaptureEdits.copy(of: other, id: id, date: revision))
            }
        }
        if result.records.count > positions.count { result.records.sort { $0.id < $1.id } }
        return result
    }

    /// The folder contains one snapshot per device. Equal timestamps on a delete and an
    /// edit resolve to deletion. Otherwise the most recent revision of each ID wins.
    static func reconcile(_ documents: [CaptureDocument]) throws -> CaptureDocument {
        var records: [UUID: Capture] = [:]
        // A legacy device can edit a record while omitting its original attribution.
        // Resolve this create-only field independently of edits and topic changes.
        var origins: [UUID: (Date, CaptureOrigin)] = [:]
        var assignments: [UUID: [CaptureCategory: CaptureTopicAssignment]] = [:]
        var deletions: [UUID: CaptureDeletion] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for document in documents {
            for var record in document.records {
                if let origin = record.origin {
                    let key = (record.createdAt, origin.source, origin.method)
                    let earlier = origins[record.id].map { key < ($0.0, $0.1.source, $0.1.method) }
                    if earlier ?? true { origins[record.id] = (record.createdAt, origin) }
                }
                record.origin = nil
                if let assignment = record.topicAssignment,
                   assignment.supersedes(assignments[record.id]?[assignment.category]) {
                    assignments[record.id, default: [:]][assignment.category] = assignment
                }
                record.topicAssignment = nil
                if let current = records[record.id] {
                    if current.updatedAt > record.updatedAt { continue }
                    if current.updatedAt == record.updatedAt {
                        if current == record { continue }
                        let currentData = try encoder.encode(current)
                        let incomingData = try encoder.encode(record)
                        if !currentData.lexicographicallyPrecedes(incomingData) { continue }
                    }
                }
                records[record.id] = record
            }
            for deletion in document.deletions {
                var winner = deletion
                if let old = deletions[deletion.id] {
                    if old == deletion { continue }
                    if old.updatedAt > deletion.updatedAt { winner = old }
                    winner.collection = [old.collection, deletion.collection].compactMap { $0 }.min {
                        ($0.date, $0.origin.source, $0.origin.method) < ($1.date, $1.origin.source, $1.origin.method)
                    }
                }
                deletions[deletion.id] = winner
            }
        }
        for (id, deletion) in deletions {
            if let record = records[id], record.updatedAt > deletion.updatedAt {
                deletions[id] = nil
            } else {
                if deletion.collection == nil, let (date, origin) = origins[id] {
                    deletions[id]?.collection = .init(date: date, origin: origin)
                }
                records[id] = nil
            }
        }
        for (id, origin) in origins { records[id]?.origin = origin.1 }
        for (id, kinds) in assignments {
            if let category = records[id]?.category { records[id]?.topicAssignment = kinds[category] }
        }
        return CaptureDocument(
            records: records.values.sorted { $0.id < $1.id },
            deletions: deletions.values.sorted { $0.id < $1.id }
        )
    }
}

private extension CaptureDocument {
    // Validated snapshots already have unique, disjoint record and deletion IDs.
    var isCanonicalSnapshot: Bool {
        records.indices.dropFirst().allSatisfy { records[$0 - 1].id < records[$0].id } &&
            deletions.indices.dropFirst().allSatisfy { deletions[$0 - 1].id < deletions[$0].id } &&
            records.allSatisfy { $0.topicAssignment == nil || $0.topicAssignment?.category == $0.category }
    }

    // The store may keep insertion order. Compare complete values, including
    // same-clock filing changes, using only a temporary index of array offsets.
    func matchesLocal(_ local: CaptureDocument) -> Bool {
        guard records.count == local.records.count, deletions.count == local.deletions.count,
              deletions == local.deletions || Set(deletions) == Set(local.deletions) else { return false }
        if records == local.records { return true }
        var positions = [UUID: Int](minimumCapacity: local.records.count)
        for i in local.records.indices { positions[local.records[i].id] = i }
        for item in records {
            guard let i = positions[item.id], local.records[i] == item else { return false }
        }
        return true
    }
}

// Only state, never microphone samples or live text. An end report supersedes
// delayed "recording" snapshots instead of resurrecting the menu-bar indicator.
struct DayRecordingPresence: Codable, Sendable, Equatable {
    enum Phase: String, Codable, Sendable { case recording, marked, paused, ended }
    let session: UUID
    let phase: Phase
    let start: Date
    let updated: Date
    let elapsed: TimeInterval

    func visible(at now: Date) -> Bool {
        phase != .ended && start <= updated && updated.timeIntervalSince(now) < 30
            && now.timeIntervalSince(updated) < 86400 && elapsed.isFinite && elapsed >= 0
    }

    func stale(at now: Date) -> Bool { now.timeIntervalSince(updated) > 150 }

    func seconds(at now: Date) -> Int {
        let advancing = (phase == .recording || phase == .marked) && !stale(at: now)
        return Int(min(3_600_000, max(0, elapsed + (advancing ? max(0, now.timeIntervalSince(updated)) : 0))))
    }

    func newer(than old: Self?, at now: Date = Date()) -> Bool {
        guard updated.timeIntervalSince(now) < 30, start <= updated, elapsed >= 0, elapsed.isFinite else { return false }
        guard let old else { return true }
        return updated > old.updated && (session != old.session || old.phase != .ended)
    }
}

struct CaptureSyncSnapshot: Codable, Equatable, Sendable {
    private(set) var format = 1
    let document: CaptureDocument
    // Optional v1 fields, so older readers still exchange records. A reply
    // confirms that a peer read a probe, never delivery of every record.
    struct Probe: Codable, Equatable, Sendable {
        let id: UUID
        let started: Date
    }
    var probe: Probe?
    var probeReplies: [UUID]?
    // Only the revision clock crosses devices. An unacknowledged edit's
    // original text stays on its owner, never as another iCloud record.
    var editParents: [String: Date]?
    var sidebarOrders: [String: SidebarOrder]?
    var sidebarAdditions: [SidebarAddition]?
    var calendarChoice: DiaryCalendarChoice?
    var recordingPresence: DayRecordingPresence?
    // Only confirmed iPhone notifications, without any additional text.
    var phoneAlerts: [UUID: Date]?
    var diaryAdditions: [CaptureBrowseCatalog.DiaryAddition]?
    let browseCatalog: CaptureBrowseCatalog.Revision?

    init(_ document: CaptureDocument, browseCatalog: CaptureBrowseCatalog.Revision? = nil) {
        self.document = document
        self.browseCatalog = browseCatalog
    }

    func validate() throws {
        guard format == 1, document.recentDeletions == nil else { throw CaptureFolderError.badSnapshot }
        let ids = document.records.map(\.id) + document.deletions.map(\.id)
        guard Set(ids).count == ids.count else { throw CaptureFolderError.badSnapshot }
    }
}

enum CaptureFolderError: LocalizedError {
    case staleFolder, badSnapshot, badAsset, unavailableAttachment, localSaveFailed

    var errorDescription: String? {
        switch self {
        case .staleFolder: "同步文件夹已不可用，请重新选择。"
        case .badSnapshot: "同步目录中的记录无法读取，请稍后重试。"
        case .badAsset: "同步附件仍在下载或校验失败，请稍后重试。"
        case .unavailableAttachment: "有本机附件无法读取，请检查文件后重试。"
        case .localSaveFailed: "同步记录暂未保存到本机，请重试。"
        }
    }
}

// Reuse only verified, locally available files. iCloud can replace an item at the
// same path, and editors can preserve mtime. Check identity and ctime as well.
final class CaptureExchangeCache: @unchecked Sendable {
    private struct Stamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t
        let modified: Int, modifiedNS: Int, changed: Int, changedNS: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.isFileURL,
                  url.withUnsafeFileSystemRepresentation({ path in path.map { Darwin.lstat($0, &info) } ?? -1 }) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNS = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNS = info.st_ctimespec.tv_nsec
        }
    }

    private let lock = NSLock()
    private var snapshots: [URL: (Stamp, CaptureSyncSnapshot)] = [:]
    private var digests: [URL: (Stamp, String)] = [:]

    // Directory-only notifications also arrive for our own writes. Compare
    // peer identities before scheduling another full exchange.
    func hasUnreadPeer(in directory: URL, excluding deviceID: UUID) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return false }
        return files.contains { file in
            guard let peer = CaptureFolderExchange.snapshotDevice(at: file), peer != deviceID else { return false }
            guard let stamp = Stamp(file) else { return true }
            return lock.withLock { snapshots[file]?.0 != stamp }
        }
    }

    func snapshot(_ url: URL, read: () throws -> CaptureSyncSnapshot) throws -> CaptureSyncSnapshot {
        guard let stamp = Stamp(url), stamp.size <= 4 * 1024 * 1024 else { return try read() }
        if let entry = lock.withLock({ snapshots[url] }), entry.0 == stamp { return entry.1 }
        let value = try read()
        if Stamp(url) == stamp {
            lock.withLock {
                if snapshots.count >= 4 && snapshots[url] == nil { snapshots.removeAll() }
                snapshots[url] = (stamp, value)
            }
        }
        return value
    }

    func digest(_ url: URL, hash: () throws -> String) throws -> String {
        guard let stamp = Stamp(url) else { return try hash() }
        if let entry = lock.withLock({ digests[url] }), entry.0 == stamp { return entry.1 }
        let value = try hash()
        if Stamp(url) == stamp {
            lock.withLock {
                if digests.count >= 1024 && digests[url] == nil { digests.removeAll() }
                digests[url] = (stamp, value)
            }
        }
        return value
    }
}

struct CaptureTransfer: Equatable, Sendable {
    enum Phase: Sendable { case idle, uploading, downloading, uploadError, downloadError }
    var phase: Phase = .idle
    var peerModified: Date?
    var readCounterpart = false
    var verificationStarted: Date?
    var receivedReply = false

    var pending: Bool { phase != .idle }

    mutating func checkUpload(at url: URL) {
        // A successful coordinated write only confirms the local change.
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                                         .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        guard let status = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys),
              status.isUbiquitousItem == true else { return }
        if status.ubiquitousItemUploadingError != nil { phase = .uploadError }
        else if phase != .downloadError && (status.ubiquitousItemIsUploading == true || status.ubiquitousItemIsUploaded == false) {
            phase = .uploading
        }
    }
}

struct CaptureFolderExchange {
    struct Result {
        let document: CaptureDocument
        let browseCatalog: CaptureBrowseCatalog?
        let diaryAdditions: [CaptureBrowseCatalog.DiaryAddition]
        let sidebarAdditions: [SidebarAddition]
        let recordingPresence: DayRecordingPresence?
        let phoneAlerts: [UUID: Date]
        let hasPeerSnapshot: Bool
        let transfer: CaptureTransfer
    }

    let folder: URL
    let localDirectory: URL
    let deviceID: UUID
    var cache = CaptureExchangeCache()
    // CloudKit pulls, file exchange and publish are strictly serialized.
    // Only a user-selected folder needs the iCloud Drive file coordinator.
    var localProjection = false
    private var cacheDirectory: URL {
        localDirectory.appendingPathComponent("Attachments/同步附件", isDirectory: true)
    }

    private static let snapshotFolder = "随手记同步数据"

    static func snapshotDirectory(in folder: URL) -> URL {
        folder.appendingPathComponent(snapshotFolder, isDirectory: true)
    }

    // Reject the data directory and its children before creating any files.
    // Never silently broaden a user's grant to the enclosing directory.
    static func selectionIssue(_ folder: URL) -> String? {
        guard folder.standardizedFileURL.pathComponents.contains(snapshotFolder) else { return nil }
        return "这是应用自动生成的内部文件夹。请返回「随手记同步数据」的上一级，选择两台设备共用的私人文件夹。"
    }

    static func snapshotDevice(at url: URL) -> UUID? {
        guard url.pathExtension == "json", url.lastPathComponent.hasPrefix("records-") else { return nil }
        return UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.dropFirst(8)))
    }

    func exchange(_ document: CaptureDocument, localBrowseCatalog: CaptureBrowseCatalog?, mobileOrders: [String: SidebarOrder]? = nil,
                  mobileCalendar: DiaryCalendarChoice? = nil, recordingPresence: DayRecordingPresence? = nil,
                  phoneAlerts: [UUID: Date]? = nil, sidebarAdditions: [SidebarAddition] = [],
                  diaryAdditions: [CaptureBrowseCatalog.DiaryAddition] = [],
                  probe: CaptureSyncSnapshot.Probe? = nil) throws -> Result {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let root = Self.snapshotDirectory(in: folder)
        let assets = root.appendingPathComponent("附件", isDirectory: true)
        try makeDirectory(assets)
        let inboxFiles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let own = root.appendingPathComponent("records-\(deviceID.uuidString).json")
        var snapshots: [CaptureDocument] = []
        var peerParents: [UUID: (revision: Date, base: Date)] = [:]
        var previous: CaptureSyncSnapshot?
        var additions: [CaptureBrowseCatalog.DiaryAddition] = []
        var sidebar = sidebarAdditions
        var peerRecording: DayRecordingPresence?
        var confirmed = [UUID: Date]()
        var choice = localBrowseCatalog?.calendarChoice ?? mobileCalendar
        var orders = mobileOrders ?? [:]
        var latestCatalog: CaptureBrowseCatalog.Revision?
        var transfer = CaptureTransfer()
        var replies: [UUID] = []
        var acknowledgements = Set<UUID>()
        for url in inboxFiles where Self.snapshotDevice(at: url) != nil {
            let ownFile = url.lastPathComponent == own.lastPathComponent
            let status = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                           .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey])
            if status?.isUbiquitousItem == true {
                if status?.ubiquitousItemDownloadingStatus != .current {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                }
                // A coordinated read can still return the previous local version
                // while iCloud fetches its replacement. Recheck even if it decodes.
                if !ownFile, status?.ubiquitousItemDownloadingError != nil {
                    transfer.phase = .downloadError
                } else if !ownFile, transfer.phase == .idle,
                          status?.ubiquitousItemIsDownloading == true ||
                          status?.ubiquitousItemDownloadingStatus == .downloaded ||
                          status?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    transfer.phase = .downloading
                }
            }
            let snapshot = try CaptureSyncSnapshot.read(from: url, cache: cache, localProjection: localProjection)
            if let update = snapshot.calendarChoice ?? snapshot.browseCatalog?.catalog.calendarChoice, update.newer(than: choice) {
                choice = update
            }
            if ownFile {
                previous = snapshot
            } else {
                snapshots.append(snapshot.document)
                // Only Mac publishes a browse catalog. A second phone (or an
                // old copy of this Mac) cannot validate the Mac ↔ iPhone path.
                if (snapshot.browseCatalog == nil) != (localBrowseCatalog == nil) {
                    transfer.readCounterpart = true
                    if let id = snapshot.probe?.id { replies.append(id) }
                    if let received = snapshot.probeReplies { acknowledgements.formUnion(received) }
                }
                if localBrowseCatalog != nil, snapshot.browseCatalog == nil, let alerts = snapshot.phoneAlerts {
                    confirmed.merge(alerts, uniquingKeysWith: max)
                }
                if let incoming = snapshot.recordingPresence, incoming.newer(than: peerRecording) {
                    peerRecording = incoming
                }
                if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    transfer.peerModified = max(transfer.peerModified ?? date, date)
                }
                if let parents = snapshot.editParents {
                    for item in snapshot.document.records {
                        if let base = parents[item.id.uuidString], base < item.updatedAt {
                            peerParents[item.id] = (item.updatedAt, base)
                        }
                    }
                }
            }
            if localBrowseCatalog != nil {
                additions += snapshot.diaryAdditions ?? []
                sidebar += snapshot.sidebarAdditions ?? []
            }
            for (key, order) in snapshot.sidebarOrders ?? [:] where order.newer(than: orders[key]) {
                orders[key] = order
            }
            if let catalog = snapshot.browseCatalog, latestCatalog.map({ $0.updatedAt < catalog.updatedAt }) ?? true {
                latestCatalog = catalog
            }
        }

        var outgoingMedia: [URL: URL] = [:]
        var localMedia: [URL: URL] = [:]
        let outgoing = try replacingFiles(in: document) { file in
            if let uploaded = outgoingMedia[file] { return uploaded }
            guard file.isFileURL else { throw CaptureFolderError.unavailableAttachment }
            let source = Self.relocatedImportedFile(for: file, localDirectory: localDirectory) ?? file
            guard let digest = try? verifiedDigest(source) else {
                guard let cached = try cachedReference(for: file) else { throw CaptureFolderError.unavailableAttachment }
                // The cache moves with the iOS container, including new captures that have never uploaded.
                let reference = try Self.parseReference(cached)
                let rebased = cacheDirectory.appendingPathComponent(reference.digest).appendingPathComponent(reference.name)
                if FileManager.default.fileExists(atPath: rebased.path) {
                    guard try verifiedDigest(rebased) == reference.digest else { throw CaptureFolderError.badAsset }
                    try copy(rebased, to: assets.appendingPathComponent(reference.digest), digest: reference.digest)
                    localMedia[cached] = rebased
                }
                outgoingMedia[file] = cached
                return cached
            }
            let name = file.lastPathComponent
            let portable = try Self.reference(digest: digest, name: name)
            let destination = assets.appendingPathComponent(digest)
            try copy(source, to: destination, digest: digest)
            outgoingMedia[file] = portable
            localMedia[portable] = source
            return portable
        }
        let baseURL = localDirectory.appendingPathComponent("edit-bases-\(deviceID.uuidString).json")
        let (resolved, nextBases, unchanged) = try merge(outgoing, previous: previous, snapshots: snapshots,
                                                       peerParents: peerParents, baseURL: baseURL)
        var merged = resolved
        // Upgrade only the winning version, on the exchange worker. Both copies
        // must be verified before replacing inline bytes with a v1 file reference.
        for index in merged.records.indices {
            guard case .image(let bytes) = merged.records[index].attachment,
                  let image = try? storeInlineImage(bytes, in: assets) else { continue }
            localMedia[image.reference] = image.local
            merged.records[index].attachment = .files([image.reference])
        }
        // Keep the store's order unless an inline image just migrated. Resolve
        // file URLs as usual, then check for in-flight edits on the main actor.
        let useLocalOrder = unchanged && merged == resolved
        let incoming = try replacingFiles(in: useLocalOrder ? outgoing : merged) { file in
            let reference = try Self.parseReference(file)
            if let existing = localMedia[file] { return existing }
            let digest = reference.digest
            let cache = cacheDirectory.appendingPathComponent(digest, isDirectory: true)
            try makeDirectory(cache)
            let destination = cache.appendingPathComponent(reference.name)
            let source = assets.appendingPathComponent(digest)
            do {
                try copy(source, to: destination, digest: digest, coordinatedSource: true)
            } catch {
                throw CaptureFolderError.badAsset
            }
            localMedia[file] = destination
            return destination
        }

        let ownCatalog = localBrowseCatalog.map { catalog in
            if let old = previous?.browseCatalog, old.catalog == catalog { return old }
            return CaptureBrowseCatalog.Revision(catalog: catalog, updatedAt: Date())
        }
        var snapshot = CaptureSyncSnapshot(merged, browseCatalog: ownCatalog)
        // Reply in the regular exchange. With deterministic file order and
        // unchanged probes, an idle round never causes another cloud write.
        snapshot.probe = probe ?? previous?.probe
        if !replies.isEmpty { snapshot.probeReplies = replies }
        if let current = snapshot.probe {
            transfer.verificationStarted = current.started
            transfer.receivedReply = acknowledgements.contains(current.id)
        }
        if localBrowseCatalog == nil {
            snapshot.calendarChoice = choice
            snapshot.recordingPresence = recordingPresence
            snapshot.phoneAlerts = phoneAlerts ?? previous?.phoneAlerts
            snapshot.sidebarOrders = mobileOrders
            // Keep unacknowledged names if the phone reselects this folder.
            var known = Set(sidebar.map(\.id))
            sidebar += (previous?.sidebarAdditions ?? []).filter { known.insert($0.id).inserted }
            if let seen = latestCatalog?.catalog.sidebarReceipts {
                sidebar.removeAll { seen.contains($0.id) }
            }
            if !sidebar.isEmpty { snapshot.sidebarAdditions = sidebar }
            // A reselected folder or a temporarily unreadable local queue must not
            // erase an addition already published but not yet acknowledged by Mac.
            let sent = Set(diaryAdditions.map(\.id))
            let receipts = latestCatalog?.catalog.diaryReceipts
            let undelivered = (previous?.diaryAdditions ?? []).filter {
                !sent.contains($0.id) && receipts?.contains($0.id) != true
            }
            let queued = undelivered + diaryAdditions
            if !queued.isEmpty { snapshot.diaryAdditions = queued }
        }
        var received = ownCatalog?.catalog ?? latestCatalog?.catalog
        if localBrowseCatalog == nil, var catalog = received, !sidebar.isEmpty {
            SidebarAddition.apply(sidebar, to: &catalog.sections)
            received = catalog
        }
        received?.calendarChoice = choice
        received?.mergeOrders(orders)
        if !nextBases.isEmpty {
            snapshot.editParents = Dictionary(uniqueKeysWithValues: nextBases.map { ($0.id.uuidString, $0.updatedAt) })
        }
        if previous != snapshot {
            if snapshot.editParents != previous?.editParents, !nextBases.isEmpty {
                try makeDirectory(localDirectory)
                try JSONEncoder().encode(nextBases).write(to: baseURL, options: .atomic)
            }
            try snapshot.write(to: own, localProjection: localProjection)
            if nextBases.isEmpty && previous?.editParents != nil { try? FileManager.default.removeItem(at: baseURL) }
        }
        if !localProjection { transfer.checkUpload(at: own) }
        return Result(document: incoming, browseCatalog: received, diaryAdditions: additions,
                      sidebarAdditions: sidebar, recordingPresence: peerRecording, phoneAlerts: confirmed, hasPeerSnapshot: !snapshots.isEmpty,
                      transfer: transfer)
    }

    private func merge(_ outgoing: CaptureDocument, previous: CaptureSyncSnapshot?, snapshots: [CaptureDocument],
                       peerParents: [UUID: (revision: Date, base: Date)], baseURL: URL) throws
        -> (document: CaptureDocument, nextBases: [Capture], unchanged: Bool) {
        // Every snapshot was read and validated this round. If all peers agree
        // and no edit awaits acknowledgement, the prior snapshot is already
        // the canonical merge. Attachments and metadata still run every time.
        let local: CaptureDocument
        if let previous, previous.document.isCanonicalSnapshot, previous.document.matchesLocal(outgoing) {
            local = previous.document
            if previous.editParents == nil, snapshots.allSatisfy({ $0 == local }) {
                return (local, [], true)
            }
        } else if let previous, previous.document != outgoing {
            local = try CaptureDocument.reconcile([previous.document, outgoing])
        } else {
            local = outgoing
        }
        let remote: CaptureDocument
        if snapshots.count == 1, let peer = snapshots.first, peer.isCanonicalSnapshot {
            remote = peer
        } else {
            remote = try CaptureDocument.reconcile(snapshots)
        }
        // Both devices may have written their own snapshots before iCloud
        // delivers either of them. Use the older base only if BOTH branches
        // identify it as their parent, never for an ordinary sequential edit.
        var pending: [UUID: Capture] = [:]
        if let parents = previous?.editParents, let data = try? Data(contentsOf: baseURL),
           let saved = try? JSONDecoder().decode([Capture].self, from: data) {
            for item in saved where parents[item.id.uuidString] == item.updatedAt { pending[item.id] = item }
        }
        let peers = Dictionary(uniqueKeysWithValues: remote.records.map { ($0.id, $0.updatedAt) })
        var common = previous?.document
        if !pending.isEmpty, var records = common?.records {
            for i in records.indices {
                let id = records[i].id
                if let old = pending[id], let peer = peerParents[id],
                   peer.base == old.updatedAt, peer.revision == peers[id] {
                    records[i] = old
                }
            }
            common?.records = records
        }
        let merged = try CaptureDocument.integrating(local, with: remote, since: common)
        var nextBases: [Capture] = []
        if let previous, !peers.isEmpty {
            let last = Dictionary(uniqueKeysWithValues: previous.document.records.map { ($0.id, $0) })
            for item in merged.records {
                guard let prior = last[item.id], let peer = peers[item.id], peer < item.updatedAt,
                      item.category == prior.category else { continue }
                // A peer with a newer revision already participated in this merge.
                let old = pending[item.id] ?? prior
                guard peer == old.updatedAt, old.updatedAt < item.updatedAt else { continue }
                nextBases.append(old)
            }
        }
        return (merged, nextBases, false)
    }

    private func storeInlineImage(_ bytes: Data, in assets: URL) throws -> (reference: URL, local: URL)? {
        guard bytes.count >= 32 * 1024,
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0, let typeID = CGImageSourceGetType(source) as String?,
              let type = UTType(typeID), type.conforms(to: .image), let suffix = type.preferredFilenameExtension
        else { return nil }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let name = "图片.\(suffix)"
        let reference = try Self.reference(digest: hash, name: name)
        let directory = cacheDirectory.appendingPathComponent(hash, isDirectory: true)
        let base = localDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path ==
                base.appendingPathComponent("Attachments/同步附件/\(hash)").path else {
            throw CaptureFolderError.badAsset
        }
        try makeDirectory(directory)
        let target = directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: target.path) {
            try bytes.write(to: target, options: .atomic)
        }
        guard try verifiedDigest(target) == hash else { throw CaptureFolderError.badAsset }
        try copy(target, to: assets.appendingPathComponent(hash), digest: hash)
        return (reference, target)
    }

    // An iOS update can move the app's data container. The cache path includes the
    // content hash, so we can locate and verify the attachment in the new container.
    private func cachedReference(for file: URL) throws -> URL? {
        try Self.cachedReference(for: file, in: cacheDirectory)
    }

    static func relocatedCachedFile(for file: URL, localDirectory: URL) -> URL? {
        let cache = localDirectory.appendingPathComponent("Attachments/同步附件", isDirectory: true)
        guard file.isFileURL, let reference = try? cachedReference(for: file, in: cache),
              let parts = try? parseReference(reference) else { return nil }
        let current = cache.appendingPathComponent(parts.digest).appendingPathComponent(parts.name)
        guard current.standardizedFileURL != file.standardizedFileURL,
              (try? digest(current)) == parts.digest else { return nil }
        return current
    }

    static func relocatedImportedFile(for file: URL, localDirectory: URL) -> URL? {
        let parts = file.standardizedFileURL.pathComponents
        let attachmentPath = ["Library", "Application Support", NevenStorage.folder, "Attachments"]
        let parent = parts.dropLast(3)
        let container = parent.dropLast(attachmentPath.count).suffix(3)
        guard file.isFileURL, parent.suffix(attachmentPath.count).elementsEqual(attachmentPath),
              container.dropLast().elementsEqual(["Data", "Application"]),
              container.last.flatMap(UUID.init(uuidString:)) != nil else { return nil }
        let relative = Array(parts.suffix(3))
        guard UUID(uuidString: relative[0]) != nil, relative[1] == "existing" || Int(relative[1]).map({ $0 >= 0 }) == true else {
            return nil
        }
        let base = localDirectory.resolvingSymlinksInPath().appendingPathComponent("Attachments", isDirectory: true)
        let current = relative.reduce(base) { $0.appendingPathComponent($1) }
        guard current != file.standardizedFileURL, current.resolvingSymlinksInPath().path == current.path,
              let values = try? current.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true else { return nil }
        return current
    }

    private static func cachedReference(for file: URL, in cacheDirectory: URL) throws -> URL? {
        let components = file.standardizedFileURL.pathComponents
        let cacheComponents = cacheDirectory.standardizedFileURL.pathComponents
        let parentComponents = components.dropLast(2)
        let relativeCachePath = ["Library", "Application Support", NevenStorage.folder, "Attachments", "同步附件"]
        let container = parentComponents.dropLast(relativeCachePath.count).suffix(3)
        let isPhoneCache = parentComponents.suffix(relativeCachePath.count).elementsEqual(relativeCachePath) &&
            container.dropLast().elementsEqual(["Data", "Application"]) &&
            container.last.flatMap(UUID.init(uuidString:)) != nil
        guard parentComponents.elementsEqual(cacheComponents) || isPhoneCache else { return nil }
        let digest = components[components.count - 2]
        guard Self.validDigest(digest) else { return nil }
        return try Self.reference(digest: digest, name: file.lastPathComponent)
    }

    private func replacingFiles(in document: CaptureDocument, _ convert: (URL) throws -> URL) throws -> CaptureDocument {
        var records = document.records
        for i in records.indices {
            if case .files(let urls) = records[i].attachment {
                let converted = try urls.map(convert)
                if converted != urls { records[i].attachment = .files(converted) }
            }
            if var receipt = records[i].feishuMedia {
                for index in receipt.items.indices {
                    if let local = receipt.items[index].localURL {
                        receipt.items[index].localURL = try convert(local)
                    }
                }
                if receipt != records[i].feishuMedia { records[i].feishuMedia = receipt }
            }
        }
        return CaptureDocument(records: records, deletions: document.deletions)
    }

    private func makeDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CaptureFolderError.badAsset }
    }

    private static func reference(digest: String, name: String) throws -> URL {
        guard validName(name) else { throw CaptureFolderError.badAsset }
        var components = URLComponents()
        components.scheme = "suishou-file"
        components.host = digest
        components.path = "/" + name
        guard let url = components.url else { throw CaptureFolderError.badAsset }
        return url
    }

    private static func parseReference(_ url: URL) throws -> (digest: String, name: String) {
        guard url.scheme == "suishou-file", let digest = url.host, validDigest(digest),
              url.pathComponents.count == 2, validName(url.lastPathComponent) else { throw CaptureFolderError.badAsset }
        return (digest, url.lastPathComponent)
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    private static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func verifiedDigest(_ url: URL) throws -> String {
        try cache.digest(url) { try Self.digest(url) }
    }

    private static func digest(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CaptureFolderError.badAsset }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func copy(_ source: URL, to destination: URL, digest: String, coordinatedSource: Bool = false) throws {
        let manager = FileManager.default
        if FileManager.default.fileExists(atPath: destination.path) {
            if (try? verifiedDigest(destination)) == digest { return }
        }
        if coordinatedSource, (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
            try? manager.startDownloadingUbiquitousItem(at: source)
        }
        let staging = destination.deletingLastPathComponent().appendingPathComponent("staging-\(UUID())")
        defer { try? manager.removeItem(at: staging) }
        func stage(_ url: URL) throws {
            guard (try? verifiedDigest(url)) == digest else { throw CaptureFolderError.badAsset }
            try manager.copyItem(at: url, to: staging)
            guard try Self.digest(staging) == digest else { throw CaptureFolderError.badAsset }
        }
        if coordinatedSource && !localProjection { try coordinate(source, read: true, action: stage) }
        else { try stage(source) }
        try coordinate(destination, read: false, localProjection: localProjection) { target in
            if manager.fileExists(atPath: target.path) {
                if (try? Self.digest(target)) == digest { return }
                _ = try manager.replaceItemAt(target, withItemAt: staging)
            } else {
                try manager.moveItem(at: staging, to: target)
            }
        }
    }
}

private extension CaptureSyncSnapshot {
    static func read(from url: URL, cache: CaptureExchangeCache, localProjection: Bool) throws -> CaptureSyncSnapshot {
        return try coordinate(url, read: true, localProjection: localProjection) { target in
            let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CaptureFolderError.badSnapshot }
            return try cache.snapshot(target) {
                let snapshot = try JSONDecoder().decode(Self.self, from: Data(contentsOf: target))
                try snapshot.validate()
                return snapshot
            }
        }
    }

    func write(to url: URL, localProjection: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(self)
        try coordinate(url, read: false, localProjection: localProjection) { target in try data.write(to: target, options: .atomic) }
    }
}

private func coordinate<Value>(_ url: URL, read: Bool, localProjection: Bool = false, action: (URL) throws -> Value) throws -> Value {
    if localProjection { return try action(url) }
    let coordinator = NSFileCoordinator()
    var error: NSError?
    var result: Result<Value, Error>?
    if read {
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { target in
            result = Result { try action(target) }
        }
    } else {
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
            result = Result { try action(target) }
        }
    }
    if let error { throw error }
    guard let result else { throw CaptureFolderError.staleFolder }
    return try result.get()
}

private final class CaptureSnapshotPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let directory: URL
    private let folder: URL
    private let scoped: Bool
    private let deviceID: UUID
    private let onChange: @Sendable () -> Void

    private let cache: CaptureExchangeCache

    init?(folder: URL, deviceID: UUID, cache: CaptureExchangeCache, onChange: @escaping @Sendable () -> Void) {
        let scoped = folder.startAccessingSecurityScopedResource()
        let directory = CaptureFolderExchange.snapshotDirectory(in: folder)
        guard (try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
            .map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true else {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            return nil
        }
        self.folder = folder
        self.scoped = scoped
        self.directory = directory.resolvingSymlinksInPath()
        self.deviceID = deviceID
        self.cache = cache
        self.onChange = onChange
        presentedItemURL = directory
        presentedItemOperationQueue = OperationQueue()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func invalidate() {
        NSFileCoordinator.removeFilePresenter(self)
        if scoped { folder.stopAccessingSecurityScopedResource() }
    }

    func presentedItemDidChange() {
        if let presentedItemURL, cache.hasUnreadPeer(in: presentedItemURL, excluding: deviceID) { onChange() }
    }

    func presentedSubitem(at url: URL, didGain version: NSFileVersion) { snapshotChanged(at: url) }
    func presentedSubitemDidAppear(at url: URL) { snapshotChanged(at: url) }
    func presentedSubitemDidChange(at url: URL) { snapshotChanged(at: url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { snapshotChanged(at: newURL) }

    private func snapshotChanged(at url: URL) {
        guard let changedDevice = CaptureFolderExchange.snapshotDevice(at: url), changedDevice != deviceID,
              url.deletingLastPathComponent().resolvingSymlinksInPath().path == directory.path else { return }
        onChange()
    }
}

@MainActor
final class CaptureFolderSync: ObservableObject {
    @Published private(set) var folderName: String?
    @Published private(set) var state: State = .ready
    // This only describes the snapshots we successfully read, not delivery.
    @Published private(set) var hasPeerSnapshot: Bool?
    @Published private(set) var transfer = CaptureTransfer()
    private(set) var diaryRevision = 0
    @Published private(set) var recordingPresence: DayRecordingPresence?
    @Published private(set) var confirmedPhoneAlerts = [UUID: Date]()
    private var sentAlerts: [UUID: Date]?

    func confirmPhoneAlerts(_ alerts: [UUID: Date]) {
        guard localBrowseCatalog == nil, sentAlerts != alerts else { return }
        sentAlerts = alerts
        schedule()
    }

    func publishRecording(_ value: DayRecordingPresence) {
        guard localBrowseCatalog == nil, value.newer(than: recordingPresence) else { return }
        if let old = recordingPresence, old.session == value.session, old.phase == value.phase,
           value.updated.timeIntervalSince(old.updated) < 40 { return }
        recordingPresence = value
        // Reuse the normal folder exchange, including the background flush.
        // No heartbeat or additional work on Apple Watch.
        if folderName != nil { syncNow() }
    }

    @Published private(set) var browseCatalog: CaptureBrowseCatalog? {
        didSet { if oldValue?.diary != browseCatalog?.diary { diaryRevision &+= 1 } }
    }
    @Published private(set) var pendingDiary: [CaptureBrowseCatalog.DiaryAddition] = [] {
        didSet { diaryRevision &+= 1 }
    }
    var acceptCalendar: ((DiaryCalendarChoice) -> Void)?
    func chooseCalendar(_ choice: DiaryCalendarChoice) {
        guard choice.valid, localBrowseCatalog == nil else { return }
        var catalog = browseCatalog ?? CaptureBrowseCatalog().unifiedNotes
        catalog.calendarChoice = choice
        updateBrowseCatalog(catalog)
        schedule()
    }

    var acceptDiary: ((CaptureBrowseCatalog.DiaryAddition) -> Bool)?
    var acceptSidebar: (([SidebarAddition]) -> Bool)?
    private var pendingSidebar: [SidebarAddition] = []

    private func queueScope(_ bookmark: Data) -> String {
        SHA256.hash(data: bookmark).map { String(format: "%02x", $0) }.joined()
    }

    var diaryScope: String? {
        #if DOT_CLOUD
        if cloud != nil { return preferences.data(forKey: bookmarkKey).map(queueScope) ?? "local" }
        if folderName == nil { return nil }
        #endif
        return preferences.data(forKey: bookmarkKey).map(queueScope)
    }

    private var diaryQueueURL: URL? {
        guard localBrowseCatalog == nil else { return nil }
        return diaryFile(preferences.data(forKey: bookmarkKey).map(queueScope) ?? "local")
    }

    private func diaryFile(_ scope: String) -> URL {
        store.localDirectory.appendingPathComponent("diary-inbox-" + scope + ".json")
    }

    private func readDiary(at url: URL) throws -> [CaptureBrowseCatalog.DiaryAddition] {
        do {
            return try JSONDecoder().decode([CaptureBrowseCatalog.DiaryAddition].self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private var sidebarQueueURL: URL {
        sidebarQueueURL(for: preferences.data(forKey: bookmarkKey))
    }

    private func sidebarQueueURL(for bookmark: Data?) -> URL {
        let key = bookmark.map(queueScope) ?? "local"
        return store.localDirectory.appendingPathComponent("sidebar-inbox-" + key + ".json")
    }

    private var sidebarQueueUnavailable = false

    private func readSidebarQueue(at url: URL) throws -> [SidebarAddition] {
        do {
            return try JSONDecoder().decode([SidebarAddition].self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private func loadSidebarQueue() {
        guard localBrowseCatalog == nil else { return }
        pendingSidebar = []
        sidebarQueueUnavailable = false
        do {
            pendingSidebar = try readSidebarQueue(at: sidebarQueueURL)
            if !pendingSidebar.isEmpty {
                var catalog = browseCatalog ?? CaptureBrowseCatalog().unifiedNotes
                SidebarAddition.apply(pendingSidebar, to: &catalog.sections)
                updateBrowseCatalog(catalog)
            }
        } catch {
            sidebarQueueUnavailable = true
        }
    }

    private func saveSidebarQueue(_ entries: [SidebarAddition]) throws {
        guard !sidebarQueueUnavailable else { throw CaptureFolderError.localSaveFailed }
        try FileManager.default.createDirectory(at: store.localDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: sidebarQueueURL, options: .atomic)
        pendingSidebar = entries
    }

    func createSidebarSection(_ name: String, in category: CaptureCategory) throws -> String {
        try createSidebarItem(name, in: category, parent: nil)
    }

    func createSidebarTopic(_ name: String, in category: CaptureCategory, sectionID: String?,
                            appearance: TopicAppearance? = nil) throws -> String {
        try createSidebarItem(name, in: category, parent: sectionID ?? category.rawValue + ".topics", appearance: appearance)
    }

    func styleSidebarTopic(_ item: InboxClassificationItem, in category: CaptureCategory,
                           look: TopicAppearance) throws {
        guard localBrowseCatalog == nil else { throw CaptureFolderError.localSaveFailed }
        if sidebarQueueUnavailable { loadSidebarQueue() }
        guard var catalog = browseCatalog,
              let current = catalog.sections[category.rawValue]?.flatMap(\.items).first(where: { $0.id == item.id }),
              current.smart == nil, current.appearance == item.appearance else { throw SidebarAddition.Issue.missingSection }
        guard let saved = look.saved(after: current.appearance), saved != current.appearance else { return }
        let change = SidebarAddition(styling: item.id, in: category, appearance: saved)
        try saveSidebarQueue(pendingSidebar + [change])
        SidebarAddition.apply([change], to: &catalog.sections)
        updateBrowseCatalog(catalog)
        schedule()
    }

    private func createSidebarItem(_ name: String, in category: CaptureCategory, parent: String?,
                                   appearance: TopicAppearance? = nil) throws -> String {
        guard localBrowseCatalog == nil else { throw CaptureFolderError.localSaveFailed }
        if sidebarQueueUnavailable { loadSidebarQueue() }
        var catalog = browseCatalog ?? CaptureBrowseCatalog().unifiedNotes
        let entry = try SidebarAddition(name, in: category, sectionID: parent,
                                        groups: catalog.sections[category.rawValue] ?? [], appearance: appearance)
        try saveSidebarQueue(pendingSidebar + [entry])
        SidebarAddition.apply([entry], to: &catalog.sections)
        updateBrowseCatalog(catalog)
        schedule()
        return entry.id.uuidString
    }

    // Do not overwrite a queue when the device is locked or its file cannot be decoded.
    private var diaryQueueUnavailable = false

    private func loadDiaryQueue() {
        pendingDiary = []
        diaryQueueUnavailable = false
        guard localBrowseCatalog == nil, let url = diaryQueueURL else { return }
        do {
            pendingDiary = try readDiary(at: url)
        } catch {
            diaryQueueUnavailable = true
        }
    }

    private func saveDiaryQueue(_ entries: [CaptureBrowseCatalog.DiaryAddition]) throws {
        guard let url = diaryQueueURL else { throw CaptureFolderError.staleFolder }
        try FileManager.default.createDirectory(at: store.localDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
        pendingDiary = entries
    }

    func appendDiary(_ entry: CaptureBrowseCatalog.DiaryAddition) throws {
        try appendDiaryBatch([entry])
    }

    func appendDiaryBatch(_ entries: [CaptureBrowseCatalog.DiaryAddition]) throws {
        if diaryQueueUnavailable { loadDiaryQueue() }
        guard !diaryQueueUnavailable, localBrowseCatalog == nil else { throw CaptureFolderError.localSaveFailed }
        var ids = Set(pendingDiary.map(\.id))
        let additions = entries.filter { ids.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        let batch = pendingDiary + additions
        let removals = Dictionary(grouping: batch.filter { $0.removedLine != nil }, by: \.day)
            .mapValues { Set($0.compactMap(\.removedLine)) }
        try saveDiaryQueue(batch.filter { removals[$0.day]?.contains($0.id) != true })
        schedule()
    }


    enum State: Equatable {
        case ready, syncing, finished(Date), failed(String)
    }

    private let store: CaptureStore
    private let preferences: UserDefaults
    private let deviceID: UUID
    private let bookmarkKey = "recordsSync.folderBookmark"
    private let folderNameKey = "recordsSync.folderName"
    private let browseCatalogKey = "recordsSync.browseCatalog"
    private let localBrowseCatalog: (() -> CaptureBrowseCatalog)?
    private let applyOrder: (([String: SidebarOrder]) -> Bool)?
    private let applyMobileTopics: (([Capture]) -> Bool)?
    private var exchangeCache = CaptureExchangeCache()
    private var job: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var scheduledIncoming: Task<Void, Never>?
    private var shouldRepeat = false
    private var retryIndex = 0
    private var transferRetry: Task<Void, Never>?
    private var openSession: UUID?
    private var presenter: CaptureSnapshotPresenter?
    private var presenterID: UUID?
    private var pendingProbe: CaptureSyncSnapshot.Probe?

    var connectionSummary: String {
        switch state {
        case .ready: return folderName == nil ? "仅本机" : "等待检查"
        case .syncing: return "正在同步"
        case .failed: return "同步失败"
        case .finished:
            switch transfer.phase {
            case .uploadError, .downloadError: return "iCloud 传输异常"
            case .uploading: return "等待上传"
            case .downloading: return "正在下载"
            case .idle: break
            }
            if !transfer.readCounterpart { return localBrowseCatalog == nil ? "等待 Mac" : "等待 iPhone" }
            if transfer.receivedReply { return "已验证双向同步" }
            if transfer.verificationStarted != nil { return "等待验证回复" }
            return localBrowseCatalog == nil ? "已读取 Mac 更新" : "已读取 iPhone 更新"
        }
    }

    func verifyConnection() {
        guard folderName != nil, job == nil else { return }
        pendingProbe = .init(id: UUID(), started: Date())
        syncNow()
    }

    init(store: CaptureStore, preferences: UserDefaults = .standard,
         localBrowseCatalog: (() -> CaptureBrowseCatalog)? = nil,
         applyOrder: (([String: SidebarOrder]) -> Bool)? = nil,
         applyMobileTopics: (([Capture]) -> Bool)? = nil) {
        self.applyOrder = applyOrder
        self.store = store
        self.preferences = preferences
        self.localBrowseCatalog = localBrowseCatalog
        self.applyMobileTopics = applyMobileTopics
        let key = "recordsSync.deviceID"
        deviceID = preferences.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        preferences.set(deviceID.uuidString, forKey: key)
        #if !BRACKET_PUBLIC_CN
        if preferences.data(forKey: bookmarkKey) != nil {
            folderName = preferences.string(forKey: folderNameKey)
        }
        #endif
        if localBrowseCatalog == nil, let data = preferences.data(forKey: browseCatalogKey) {
                if let saved = try? JSONDecoder().decode(CaptureBrowseCatalog.self, from: data) {
                    let normalized = saved.unifiedNotes
                    browseCatalog = normalized
                    if normalized != saved, let encoded = try? JSONEncoder().encode(normalized) {
                        preferences.set(encoded, forKey: browseCatalogKey)
                    }
                }
        }
        #if DOT_CLOUD
        if preferences.bool(forKey: cloudKey) {
            attachPrivateCloud()
            if !preferences.bool(forKey: verifiedKey) { pendingProbe = .init(id: UUID(), started: Date()) }
        } else if preferences.object(forKey: cloudKey) != nil {
            // Pausing CloudKit must never silently re-enable the old folder.
            folderName = nil
        }
        #endif
        loadDiaryQueue()
        loadSidebarQueue()
        store.onLocalSyncChange = { [weak self] in self?.schedule() }
    }

    #if BRACKET_CLOUD
    private var cloud: (transport: any CloudTransport, replica: CloudReplica)?

    // Only explicitly provisioned, empty pilot stores are eligible. No reading
    // folder bookmarks or automatically migrating existing accounts.
    func connectCloud(_ transport: any CloudTransport) throws {
        guard job == nil, cloud == nil, folderName == nil,
              preferences.data(forKey: bookmarkKey) == nil,
              store.localDirectory.lastPathComponent == "CloudTrial" else {
            throw CloudIdentityError.invalidContainer
        }
        let replica = CloudReplica(folder: store.localDirectory.appendingPathComponent("Replica"), writer: deviceID)
        cloud = (transport, replica)
        folderName = "CloudKit"
    }
    #endif

    #if DOT_CLOUD
    private let cloudKey = "recordsSync.cloudKit.enabled"
    private let verifiedKey = "recordsSync.cloudKit.verified"
    private var idleRefresh: Task<Void, Never>?
    var onCloudActivation: (() -> Void)?
    var usingCloudKit: Bool { cloud != nil }
    var legacyFolderName: String? {
        #if BRACKET_PUBLIC_CN
        return nil
        #else
        guard preferences.data(forKey: bookmarkKey) != nil else { return nil }
        return preferences.string(forKey: folderNameKey)
        #endif
    }

    private func attachPrivateCloud() {
        #if BRACKET_PUBLIC_CN
        guard PublicEdition.supportsCloud else {
            state = .failed("此版本暂不支持 iCloud 同步，记录保存在本机。")
            return
        }
        #endif
        let replica = CloudReplica.account(in: store.localDirectory, writer: deviceID)
        #if os(macOS) && !BRACKET_PUBLIC_CN
        cloud = (MacRelayClient(), replica)
        #else
        cloud = (PrivateCloud(), replica)
        #endif
        #if os(macOS)
        // The menu bar and quick capture remain available with no open window.
        idleRefresh?.cancel()
        idleRefresh = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                guard let self, self.usingCloudKit else { return }
                if self.openSession == nil && self.job == nil { self.syncNow() }
            }
        }
        #endif
        folderName = "iCloud"
        onCloudActivation?()
    }

    private func changeTransport() {
        scheduled?.cancel()
        scheduled = nil
        idleRefresh?.cancel()
        idleRefresh = nil
        stopObservingFolder()
        exchangeCache = CaptureExchangeCache()
        cloud = nil
        folderName = nil
        pendingProbe = nil
        hasPeerSnapshot = nil
        transfer = CaptureTransfer()
        confirmedPhoneAlerts = [:]
        preferences.removeObject(forKey: verifiedKey)
        state = .ready
    }

    func setCloudKitEnabled(_ enabled: Bool) {
        guard job == nil, enabled != usingCloudKit else { return }
        changeTransport()
        preferences.set(enabled, forKey: cloudKey)
        guard enabled else { return }
        attachPrivateCloud()
        guard usingCloudKit else {
            preferences.set(false, forKey: cloudKey)
            return
        }
        verifyConnection()
    }

    // Deliberate rollback only. Do not resolve or write the legacy bookmark
    // on launch, a temporary network error or an iCloud account change.
    func resumeLegacyFolder() {
        guard job == nil, let name = legacyFolderName else { return }
        changeTransport()
        preferences.removeObject(forKey: cloudKey)
        folderName = name
        verifyConnection()
    }
    #endif

    func connect(to url: URL) {
        #if !BRACKET_PUBLIC_CN
        #if BRACKET_CLOUD
        guard cloud == nil else { return }
        #endif
        guard job == nil else { return }
        if let issue = CaptureFolderExchange.selectionIssue(url) {
            state = .failed(issue)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw CaptureFolderError.staleFolder }
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            // Bring locally created rows to the first sync folder. Pending
            // changes belonging to another folder stay with that folder.
            if localBrowseCatalog == nil, preferences.data(forKey: bookmarkKey) == nil {
                // Finish persistence before changing the active folder. A locked
                // or corrupt queue must leave the current sidebar intact.
                let offlineURL = diaryFile("local")
                let additions = try readDiary(at: offlineURL)
                if !additions.isEmpty {
                    let target = diaryFile(queueScope(bookmark))
                    var combined = try readDiary(at: target)
                    var ids = Set(combined.map(\.id))
                    combined += additions.filter { ids.insert($0.id).inserted }
                    try JSONEncoder().encode(combined).write(to: target, options: .atomic)
                }
                let local = try readSidebarQueue(at: sidebarQueueURL)
                if !local.isEmpty {
                    let target = sidebarQueueURL(for: bookmark)
                    var combined = try readSidebarQueue(at: target)
                    let known = Set(combined.map(\.id))
                    combined += local.filter { !known.contains($0.id) }
                    try JSONEncoder().encode(combined).write(to: target, options: .atomic)
                    try FileManager.default.removeItem(at: sidebarQueueURL)
                }
                if !additions.isEmpty { try FileManager.default.removeItem(at: offlineURL) }
            }
            stopObservingFolder()
            exchangeCache = CaptureExchangeCache()
            updateBrowseCatalog(nil)
            #if DOT_CLOUD
            preferences.removeObject(forKey: cloudKey)
            #endif
            preferences.set(bookmark, forKey: bookmarkKey)
            loadDiaryQueue()
            loadSidebarQueue()
            preferences.set(url.lastPathComponent, forKey: folderNameKey)
            confirmedPhoneAlerts = [:]
            folderName = url.lastPathComponent
            hasPeerSnapshot = nil
            transfer = CaptureTransfer()
            observeFolder(url)
            verifyConnection()
        } catch {
            state = .failed("无法使用这个文件夹，请在 iCloud 云盘里重新选择。")
        }
        #endif
    }

    func disconnect() {
        #if BRACKET_CLOUD
        guard cloud == nil else { return }
        #endif
        guard job == nil else { return }
        scheduled?.cancel()
        scheduled = nil
        stopObservingFolder()
        exchangeCache = CaptureExchangeCache()
        preferences.removeObject(forKey: bookmarkKey)
        loadDiaryQueue()
        preferences.removeObject(forKey: folderNameKey)
        updateBrowseCatalog(nil)
        loadSidebarQueue()
        folderName = nil
        pendingProbe = nil
        recordingPresence = nil
        confirmedPhoneAlerts = [:]
        hasPeerSnapshot = nil
        transfer = CaptureTransfer()
        state = .ready
    }

    func runWhileOpen() async {
        guard !Task.isCancelled else { return }
        let session = UUID()
        openSession = session
        defer { if openSession == session { stopWatching() } }
        syncNow()
        while openSession == session {
            let checking = transfer.verificationStarted.map { Date().timeIntervalSince($0) < 90 } == true && !transfer.receivedReply
            do { try await Task.sleep(for: .seconds(checking ? 4 : 20)) } catch { return }
            guard openSession == session else { return }
            if job == nil { syncNow() }
        }
    }

    func stopWatching() {
        openSession = nil
        stopObservingFolder()
    }

    // A background transition can suspend the debounce timer before it fires.
    func flushPendingChanges() async {
        while !Task.isCancelled {
            if scheduled != nil {
                scheduled?.cancel()
                scheduled = nil
                syncNow()
            }
            guard let active = job else { return }
            await active.value
        }
    }

    func syncNow() {
        #if DOT_CLOUD
        guard folderName != nil else { return }
        #endif
        #if BRACKET_CLOUD
        let route = cloud
        #if BRACKET_PUBLIC_CN
        // No import or rollback path into a personal iCloud Drive snapshot.
        guard route != nil else { return }
        #endif
        guard let bookmark = route == nil ? preferences.data(forKey: bookmarkKey) : Data() else { return }
        #else
        guard let bookmark = preferences.data(forKey: bookmarkKey) else { return }
        #endif
        guard job == nil else { shouldRepeat = true; return }
        guard let document = store.folderSyncDocument else {
            state = .failed("本机记录暂时无法读取。")
            return
        }
        let cache = exchangeCache
        let directory = store.localDirectory
        let deviceID = deviceID
        let outgoingCatalog = localBrowseCatalog?()
        let presence = recordingPresence
        let alerts = sentAlerts
        let mobileCalendar = browseCatalog?.calendarChoice
        let mobileOrders = browseCatalog?.sidebarOrders
        if sidebarQueueUnavailable { loadSidebarQueue() }
        let sidebar = pendingSidebar
        if diaryQueueUnavailable { loadDiaryQueue() }
        let additions = pendingDiary
        let probe = pendingProbe
        scheduled?.cancel()
        scheduled = nil
        transferRetry?.cancel()
        transferRetry = nil
        scheduledIncoming?.cancel()
        scheduledIncoming = nil
        state = .syncing
        job = Task {
            defer {
                job = nil
                if shouldRepeat {
                    shouldRepeat = false
                    syncNow()
                }
            }
            do {
                #if BRACKET_CLOUD
                if let route { try await route.transport.pull(route.replica) }
                #endif
                let url = try await Task.detached(priority: .utility) {
                    #if BRACKET_CLOUD
                    if let route { return route.replica.folder }
                    #endif
                    var stale = false
                    let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
                    guard !stale else { throw CaptureFolderError.staleFolder }
                    return url
                }.value
                observeFolder(url)
                #if BRACKET_CLOUD
                let localProjection = route != nil
                #else
                let localProjection = false
                #endif
                let incoming = try await Task.detached(priority: .utility) {
                    try CaptureFolderExchange(folder: url, localDirectory: directory, deviceID: deviceID, cache: cache,
                                              localProjection: localProjection)
                        .exchange(document, localBrowseCatalog: outgoingCatalog, mobileOrders: mobileOrders, mobileCalendar: mobileCalendar,
                                  recordingPresence: presence, phoneAlerts: alerts, sidebarAdditions: sidebar, diaryAdditions: additions, probe: probe)
                }.value
                #if BRACKET_CLOUD
                if let route { try await route.transport.push(route.replica) }
                #endif
                if observeFolder(url) { scheduleIncoming() }
                guard try store.applyFolderSync(incoming.document, since: document) else { throw CaptureFolderError.localSaveFailed }
                // Resolve parents and topic IDs before applying assignments or drag positions.
                if localBrowseCatalog != nil, let report = incoming.recordingPresence,
                   report.newer(than: recordingPresence) {
                    recordingPresence = report
                }
                if localBrowseCatalog != nil, confirmedPhoneAlerts != incoming.phoneAlerts {
                    confirmedPhoneAlerts = incoming.phoneAlerts
                }
                if let acceptSidebar {
                    let additions = incoming.sidebarAdditions.filter { outgoingCatalog?.sidebarReceipts?.contains($0.id) != true }
                    if !additions.isEmpty {
                        guard acceptSidebar(additions) else { throw CaptureFolderError.localSaveFailed }
                        shouldRepeat = true
                    }
                }
                if let applyMobileTopics, !applyMobileTopics(store.records) { throw CaptureFolderError.localSaveFailed }
                if let applyOrder, !applyOrder(incoming.browseCatalog?.sidebarOrders ?? [:]) { throw CaptureFolderError.localSaveFailed }
                if localBrowseCatalog == nil {
                    var received = incoming.browseCatalog ?? browseCatalog
                    if !pendingSidebar.isEmpty || !incoming.sidebarAdditions.isEmpty {
                        // Include edits made while file coordination was in progress.
                        var kept = incoming.sidebarAdditions
                        let known = Set(kept.map(\.id))
                        kept += pendingSidebar.filter { !known.contains($0.id) && received?.sidebarReceipts?.contains($0.id) != true }
                        if kept != pendingSidebar { try saveSidebarQueue(kept) }
                        if !kept.isEmpty {
                            var catalog = received ?? CaptureBrowseCatalog().unifiedNotes
                            SidebarAddition.apply(kept, to: &catalog.sections)
                            received = catalog
                        }
                    }
                    if let choice = browseCatalog?.calendarChoice, choice.newer(than: received?.calendarChoice) {
                        received?.calendarChoice = choice
                    }
                    received?.mergeOrders(browseCatalog?.sidebarOrders ?? [:])
                    updateBrowseCatalog(received)
                    if let receipts = received?.diaryReceipts, !pendingDiary.isEmpty {
                        let remaining = pendingDiary.filter { !receipts.contains($0.id) }
                        if remaining.count != pendingDiary.count {
                            try saveDiaryQueue(remaining)
                            shouldRepeat = true
                        }
                    }
                } else if let acceptDiary {
                    if let choice = incoming.browseCatalog?.calendarChoice { acceptCalendar?(choice) }
                    for entry in incoming.diaryAdditions where outgoingCatalog?.diaryReceipts?.contains(entry.id) != true {
                        guard acceptDiary(entry) else { throw CaptureFolderError.localSaveFailed }
                        shouldRepeat = true
                    }
                }
                if hasPeerSnapshot != incoming.hasPeerSnapshot { hasPeerSnapshot = incoming.hasPeerSnapshot }
                pendingProbe = nil
                if transfer != incoming.transfer { transfer = incoming.transfer }
                #if DOT_CLOUD
                if usingCloudKit && incoming.transfer.receivedReply && !preferences.bool(forKey: verifiedKey) {
                    preferences.set(true, forKey: verifiedKey)
                }
                #endif
                if incoming.transfer.pending { retryPendingTransfer() }
                else { retryIndex = 0 }
                state = .finished(Date())
            } catch let error as CaptureFolderError {
                state = .failed(error.localizedDescription)
                if case .badAsset = error { retryPendingTransfer() }
            } catch {
                #if BRACKET_CLOUD
                if route != nil {
                    let reason = (error as? CloudIdentityError) ?? .incomplete
                    state = .failed(reason.localizedDescription)
                    if [.offline, .incomplete].contains(reason) { retryPendingTransfer() }
                    return
                }
                #endif
                state = .failed("同步文件暂时无法读取或写入，请检查 iCloud 云盘后重试。")
            }
        }
    }

    @discardableResult
    private func observeFolder(_ url: URL) -> Bool {
        #if BRACKET_CLOUD
        guard cloud == nil else { return false }
        #endif
        guard openSession != nil, presenter == nil else { return false }
        let id = UUID()
        presenter = CaptureSnapshotPresenter(folder: url, deviceID: deviceID, cache: exchangeCache) { [weak self] in
            Task { @MainActor in
                guard let self, self.presenterID == id else { return }
                self.scheduleIncoming()
            }
        }
        guard presenter != nil else { return false }
        presenterID = id
        return true
    }

    private func stopObservingFolder() {
        transferRetry?.cancel()
        transferRetry = nil
        retryIndex = 0
        presenterID = nil
        presenter?.invalidate()
        presenter = nil
        scheduledIncoming?.cancel()
        scheduledIncoming = nil
    }

    // iCloud may notify us before a snapshot or its attachments finish downloading.
    // Retry briefly while visible, then rely on the ordinary 20-second poll.
    private func retryPendingTransfer() {
        let delays = [1, 3, 7]
        guard openSession != nil, retryIndex < delays.count, transferRetry == nil else { return }
        let delay = delays[retryIndex]
        retryIndex += 1
        transferRetry = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            transferRetry = nil
            syncNow()
        }
    }

    private func scheduleIncoming() {
        guard scheduledIncoming == nil else { return }
        scheduledIncoming = Task {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            scheduledIncoming = nil
            syncNow()
        }
    }

    var insightCatalog: CaptureBrowseCatalog {
        localBrowseCatalog?() ?? browseCatalog ?? CaptureBrowseCatalog().unifiedNotes
    }

    // Keep the same UUID from the first drop through to the Mac and phone
    // catalogs. Drafting a topic doesn't enqueue it or schedule a sync.
    func draftFilingTopic(_ name: String, in category: CaptureCategory, pending: [SidebarAddition],
                          sectionID: String? = nil) throws -> SidebarAddition {
        var sections = insightCatalog.sections
        SidebarAddition.apply(pending, to: &sections)
        let groups = sections[category.rawValue] ?? []
        let standard = category.rawValue + ".topics"
        let parent = sectionID ?? groups.first(where: { $0.id == standard })?.id
            ?? groups.first(where: { !$0.reserved && $0.id != "task.importedHistory" })?.id ?? standard
        return try SidebarAddition(name, in: category, sectionID: parent, groups: groups)
    }

    func fileBoard(_ decisions: [UUID: FilingDecision], category: CaptureCategory,
                   preview: [UUID: Capture], additions: [SidebarAddition],
                   tasks: [FilingTask] = [], dates: [UUID: FilingDate] = [:]) throws {
        let selected = Set(decisions.values)
        let used = additions.filter { selected.contains(.topic($0.id.uuidString)) }
        if !used.isEmpty, sidebarQueueUnavailable { loadSidebarQueue() }
        var catalog = insightCatalog
        // Revalidate against the live sidebar (including all other drafts)
        // before touching either file. Discard any topic left empty by a drag.
        for topic in used {
            guard topic.category == category, let section = topic.sectionID else { throw SidebarAddition.Issue.invalidCategory }
            _ = try SidebarAddition(topic.name, in: category, sectionID: section,
                                    groups: catalog.sections[category.rawValue] ?? [])
            SidebarAddition.apply([topic], to: &catalog.sections)
        }
        let previousQueue = pendingSidebar
        let saved = store.filePreview(decisions, category: category, preview: preview, catalog: catalog,
                                      tasks: tasks, dates: dates) {
            guard !used.isEmpty else { return }
            if localBrowseCatalog != nil {
                guard acceptSidebar?(used) == true else { throw CaptureFolderError.localSaveFailed }
            } else {
                try saveSidebarQueue(previousQueue + used)
            }
        }
        guard saved else {
            struct FilingIssue: LocalizedError { let errorDescription: String? }
            let reason = store.errorMessage ?? "保存失败，未执行本次整理。"
            store.clearError()
            if pendingSidebar != previousQueue { try saveSidebarQueue(previousQueue) }
            throw FilingIssue(errorDescription: reason)
        }
        if localBrowseCatalog == nil, !used.isEmpty { updateBrowseCatalog(catalog) }
    }

    func publishFiling() -> Bool {
        let saved = applyMobileTopics?(store.records) ?? true
        schedule()
        return saved
    }

    func reorderSidebar(_ id: String, in category: CaptureCategory, section: String?, before target: String?) -> Bool {
        let key = category.rawValue
        var catalog = browseCatalog ?? CaptureBrowseCatalog().unifiedNotes
        guard var groups = catalog.sections[key], SidebarOrder.move(id, section: section, before: target, in: &groups) else { return false }
        catalog.mergeOrders([key: SidebarOrder(groups, after: catalog.sidebarOrders?[key])])
        updateBrowseCatalog(catalog)
        schedule()
        return true
    }

    private func updateBrowseCatalog(_ incoming: CaptureBrowseCatalog?) {
        let catalog = incoming?.unifiedNotes
        guard catalog != browseCatalog else { return }
        if let catalog, let encoded = try? JSONEncoder().encode(catalog) {
            preferences.set(encoded, forKey: browseCatalogKey)
        } else {
            preferences.removeObject(forKey: browseCatalogKey)
        }
        browseCatalog = catalog
    }

    func schedule() {
        // Bound the wait from the first edit, even during continuous input.
        guard folderName != nil, scheduled == nil else { return }
        scheduled = Task {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            scheduled = nil
            syncNow()
        }
    }
}
