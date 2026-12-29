import Foundation
import CloudKit

// Exercises the real two platform coordinators without an Apple account.
// The wire is intentionally separate from the signed CloudKit acceptance run.
private actor TestWire: CloudTransport {
    var connected = true
    var owner = "user A"
    var rows = [String: CloudRow]()
    var files = [String: URL]()
    var changed = 0
    func network(_ enabled: Bool) { connected = enabled }
    func signIn(_ account: String) { owner = account }
    func pull(_ replica: CloudReplica) throws {
        guard connected else { throw CloudIdentityError.unavailable }
        try CloudOwner.check(owner, in: replica.folder)
        for row in rows.values where row.writer != replica.writer {
            if let file = files[row.name] { try replica.install(row, source: file) }
        }
        try replica.materialize(Array(rows.values))
    }
    func push(_ replica: CloudReplica) throws {
        guard connected else { throw CloudIdentityError.unavailable }
        try CloudOwner.check(owner, in: replica.folder)
        let updates = try replica.outgoing()
        changed = updates.values.filter { rows[$0.name] != $0 }.count
        rows = rows.filter { $0.value.writer != replica.writer }
        for row in updates.values {
            try row.validate()
            rows[row.name] = row
            if let key = row.asset { files[row.name] = replica.assets.appendingPathComponent(key) }
        }
    }
}

@main @MainActor
struct CloudReplicaTests {
    static func cycle(_ sync: CaptureFolderSync, expectFailure: Bool = false) async throws {
        sync.syncNow()
        await sync.flushPendingChanges()
        if case .failed(let detail) = sync.state {
            if expectFailure { return }
            print(detail)
            throw CloudIdentityError.incomplete
        }
        guard !expectFailure, case .finished = sync.state else { throw CloudIdentityError.incomplete }
    }

    static func testCodec(_ root: URL) throws {
        let writer = CloudReplica(folder: root.appendingPathComponent("origin"), writer: UUID())
        let peer = CloudReplica(folder: root.appendingPathComponent("receiver"), writer: UUID())
        let zone = CKRecordZone(zoneName: "Pilot-" + UUID().uuidString).zoneID
        try FileManager.default.createDirectory(at: writer.assets, withIntermediateDirectories: true)
        let bytes = Data(repeating: 41, count: 900_000)
        let key = CloudRow.digest(bytes)
        let file = writer.assets.appendingPathComponent(key)
        try bytes.write(to: file)
        let asset = CloudRow(writer: writer.writer, key: "asset." + key, body: Data())
        let blob = try CloudRecordCodec.encode(asset, zoneID: zone, fields: nil, local: writer, temporary: root)
        let received = try CloudRecordCodec.decode(blob, zoneID: zone, at: peer)
        let copy = try Data(contentsOf: peer.assets.appendingPathComponent(key))
        precondition(received == asset && bytes == copy)
        let other = CKRecordZone(zoneName: "wrong").zoneID
        do {
            _ = try CloudRecordCodec.decode(blob, zoneID: other, at: peer)
            throw CloudIdentityError.incomplete
        } catch CaptureFolderError.badSnapshot {}
        let bad = root.appendingPathComponent("bad")
        try Data([42]).write(to: bad)
        blob["blob"] = CKAsset(fileURL: bad)
        do {
            _ = try CloudRecordCodec.decode(blob, zoneID: zone, at: peer)
            throw CloudIdentityError.incomplete
        } catch CaptureFolderError.badAsset {}
        let intact = try Data(contentsOf: peer.assets.appendingPathComponent(key))
        precondition(intact == bytes)
        var header = CaptureSyncSnapshot(CaptureDocument())
        header.phoneAlerts = [UUID(): Date(), UUID(): Date()]
        let small = CloudRow(writer: writer.writer, key: "header", body: try JSONEncoder().encode(header))
        let pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted]
        let alternate = CloudRow(writer: writer.writer, key: "header", body: try pretty.encode(header))
        precondition(alternate.body != small.body && alternate == small)
        let first = try CloudRecordCodec.encode(small, zoneID: zone, fields: nil, local: writer, temporary: root)
        let archive = NSKeyedArchiver(requiringSecureCoding: true)
        first.encodeSystemFields(with: archive)
        archive.finishEncoding()
        header.editParents = [String(repeating: "A", count: 300_000): Date()]
        let large = CloudRow(writer: writer.writer, key: "header", body: try JSONEncoder().encode(header))
        let record = try CloudRecordCodec.encode(large, zoneID: zone, fields: archive.encodedData, local: writer, temporary: root)
        let decoded = try CloudRecordCodec.decode(record, zoneID: zone, at: peer)
        precondition(decoded == large && record["blob"] != nil && first.recordID == record.recordID)
        print("PASS CKRecord, CKAsset, oversized payload, stable header, wrong zone and corrupt bytes")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try testCodec(root)
        let wire = TestWire()
        let sandbox = UserDefaults(suiteName: UUID().uuidString)!
        let realPath = CaptureStore(fileURL: root.appendingPathComponent("existing/captures.json"))
        let isolated = CaptureFolderSync(store: realPath, preferences: sandbox)
        do {
            try isolated.connectCloud(wire)
            throw CloudIdentityError.incomplete
        } catch CloudIdentityError.invalidContainer {}
        sandbox.removeObject(forKey: "recordsSync.deviceID")
        print("PASS normal store refused")
        let left = root.appendingPathComponent("mac/CloudTrial"), right = root.appendingPathComponent("phone/CloudTrial")
        let desktop = CaptureStore(fileURL: left.appendingPathComponent("captures.json"))
        var phone = CaptureStore(fileURL: right.appendingPathComponent("captures.json"))
        let a = UUID().uuidString, b = UUID().uuidString
        let one = UserDefaults(suiteName: a)!, two = UserDefaults(suiteName: b)!
        defer { one.removePersistentDomain(forName: a); two.removePersistentDomain(forName: b) }
        var catalog = CaptureBrowseCatalog()
        let taskKey = CaptureCategory.task.rawValue
        let x = InboxClassificationItem(id: UUID().uuidString, name: "工作")
        let y = InboxClassificationItem(id: UUID().uuidString, name: "学习")
        let section = UUID().uuidString
        catalog.sections[taskKey] = [.init(id: section, name: "项目", items: [x,y])]
        catalog.diary = ["2026-02-14": [.init(id: UUID(), time: "08:00", section: "工作", sentence: "整理计划", sources: [], supplemental: false)]]
        let mac = CaptureFolderSync(store: desktop, preferences: one, localBrowseCatalog: { catalog },
                                    applyOrder: { catalog.mergeOrders($0); return true })
        var mobile = CaptureFolderSync(store: phone, preferences: two)
        try mac.connectCloud(wire)
        try mobile.connectCloud(wire)
        try await cycle(mobile)
        try await cycle(mac)
        precondition(desktop.records.isEmpty && phone.records.isEmpty)
        let note = desktop.add("照片笔记", kindOverride: .thought, attachment: .image(Data([1,2,3])))!
        let task = desktop.add("看展", kindOverride: .task, topicID: x.id)!
        let file = left.appendingPathComponent("说明.txt")
        let bytes = Data(repeating: 7, count: 900_000)
        try bytes.write(to: file)
        let link = desktop.add("链接", link: URL(string: "https://example.org"), kindOverride: .article, attachment: .files([file]))!
        try await cycle(mac)
        try await cycle(mobile)
        precondition(phone.records.count == 3 && mobile.browseCatalog?.diary == catalog.diary)
        guard case .files(let urls) = phone.records.first(where: { $0.id == link.id })?.attachment,
              urls.first != file, try Data(contentsOf: urls[0]) == bytes else { throw CaptureFolderError.badAsset }
        precondition(phone.records.first { $0.id == note.id }?.attachment == note.attachment)
        print("PASS empty devices, note, task, collection, image, attachment and diary")
        precondition(mobile.reorderSidebar(y.id, in: .task, section: section, before: x.id))
        try await cycle(mobile)
        try await cycle(mac)
        precondition(catalog.sections[taskKey]?.first { $0.id == section }?.items.first?.id == y.id)
        print("PASS sidebar reorder")
        await wire.network(false)
        precondition(phone.setTaskMarkdown("第一行\n第二行", for: task.id))
        try await cycle(mobile, expectFailure: true)
        phone = CaptureStore(fileURL: right.appendingPathComponent("captures.json"))
        mobile = CaptureFolderSync(store: phone, preferences: two)
        try mobile.connectCloud(wire)
        await wire.network(true)
        try await cycle(mobile)
        try await cycle(mac)
        precondition(desktop.records.first { $0.id == task.id }?.taskMarkdown == "第一行\n第二行")
        try await cycle(mobile)
        precondition(phone.setTaskMarkdown("第一行\n乙", for: task.id))
        precondition(desktop.setTaskMarkdown("甲\n第二行", for: task.id))
        try await cycle(mac)
        try await cycle(mobile)
        try await cycle(mac)
        precondition(desktop.records.first { $0.id == task.id }?.taskMarkdown == "甲\n乙")
        print("PASS offline, relaunch, reconnect, concurrent edits")
        precondition(phone.delete(note.id))
        try await cycle(mobile)
        try await cycle(mac)
        precondition(desktop.wasDeleted(note.id))
        precondition(phone.restoreDeleted(note.id))
        try await cycle(mobile)
        try await cycle(mac)
        precondition(desktop.records.contains { $0.id == note.id })
        print("PASS tombstone and restore")
        let folder = left.appendingPathComponent("Replica")
        precondition(CloudOwner.matches("user A", in: folder))
        precondition(!CloudOwner.matches("user B", in: folder))
        precondition(!CloudOwner.matches("user A", in: root))
        await wire.signIn("user B")
        try await cycle(mac, expectFailure: true)
        await wire.signIn("user A")
        try await cycle(mac)
        print("PASS account change blocked, original account resumed")
        let bulk = root.appendingPathComponent("bulk/CloudTrial")
        try FileManager.default.createDirectory(at: bulk, withIntermediateDirectories: true)
        var records = [Capture]()
        for _ in 0..<10000 {
            records.append(Capture(id: UUID(), text: "测试", kind: .task, createdAt: task.createdAt,
                                   completed: false, updatedAt: task.updatedAt))
        }
        let url = bulk.appendingPathComponent("captures.json")
        try JSONEncoder().encode(CaptureDocument(records: records)).write(to: url)
        let large = CaptureStore(fileURL: url)
        let largeSync = CaptureFolderSync(store: large, preferences: one)
        let independent = TestWire()
        try largeSync.connectCloud(independent)
        try await cycle(largeSync)
        precondition(large.setTaskMarkdown("只改一条", for: records[93].id))
        try await cycle(largeSync)
        let written = await independent.changed
        precondition(written == 1)
        try await cycle(largeSync)
        let idle = await independent.changed
        precondition(idle == 0)
        print("PASS 10000 entries, one edit = one changed row, idle = zero")
    }
}
