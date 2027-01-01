import Foundation

@MainActor
private struct Device {
    let store: CaptureStore
    let exchange: CaptureFolderExchange
    var document: CaptureDocument { store.folderSyncDocument! }
    var snapshot: URL {
        CaptureFolderExchange.snapshotDirectory(in: exchange.folder)
            .appendingPathComponent("records-\(exchange.deviceID.uuidString).json")
    }

    init(_ root: URL, _ name: String) {
        let local = root.appendingPathComponent(name)
        store = CaptureStore(fileURL: local.appendingPathComponent("captures.json"))
        exchange = CaptureFolderExchange(folder: root.appendingPathComponent("shared"),
                                         localDirectory: local, deviceID: UUID())
    }

    @discardableResult
    func sync(_ catalog: CaptureBrowseCatalog? = nil, duringRead: () -> Void = {}) throws -> CaptureBrowseCatalog? {
        let base = document
        let result = try exchange.exchange(base, localBrowseCatalog: catalog)
        duringRead()
        let applied = try store.applyFolderSync(result.document, since: base)
        precondition(applied)
        return result.browseCatalog
    }
}

@main @MainActor
struct CaptureSyncFlow {
    static func concurrentEdits(_ root: URL) throws {
        let mac = Device(root, "desktop"), phone = Device(root, "phone")
        let body = "- 甲\n- 乙\n\n|A|B|\n|---|---|\n|1|2|\n"
        let a = body.replacingOccurrences(of: "甲", with: "**甲**")
        let b = body.replacingOccurrences(of: "|1|", with: "|3|")
        let expected = a.replacingOccurrences(of: "|1|", with: "|3|")
        precondition(CaptureEdits.text(base: body, local: a, remote: b) == expected)
        precondition(CaptureEdits.text(base: body, local: a, remote: a) == a)
        precondition(CaptureEdits.text(base: body, local: a, remote: "- 丙\n" + body.dropFirst(4)) == nil)
        precondition(CaptureEdits.text(base: "a", local: "a\nb", remote: "a\nc") == "a\nc\nb")
        precondition(CaptureEdits.text(base: "a\nb\nc", local: "a\nc", remote: "a\nB\nc") == nil)
        let x = root.appendingPathComponent("x"), y = root.appendingPathComponent("y")
        let files = try CaptureEdits.files(base: nil, local: .files([x]), remote: .files([y]))
        precondition(files == .files([y, x]))
        let task = mac.store.add("清单", kindOverride: .task, formattedBody: ("清单", body))!
        func read(_ device: Device) -> Capture { device.store.records.first { $0.id == task.id }! }
        try mac.sync()
        try phone.sync()
        precondition(mac.store.setTaskMarkdown(a, for: task.id))
        precondition(phone.store.setTaskMarkdown(b, for: task.id))
        try mac.sync()
        try phone.sync()
        try mac.sync()
        precondition(read(phone).taskMarkdown == expected && read(mac) == read(phone))
        precondition(phone.store.setTaskMarkdown("手机", for: task.id))
        precondition(mac.store.setTaskMarkdown("电脑", for: task.id))
        try phone.sync()
        try mac.sync()
        try phone.sync()
        try mac.sync()
        for device in [mac, phone] {
            let copies = device.store.records.filter { $0.category == .idea }
            precondition(copies.count == 1 && copies[0].unifiedNoteText.contains("手机"))
            precondition(copies[0].dueDate == nil && read(device).taskMarkdown == "电脑")
        }
        precondition(mac.store.setTaskMarkdown(body, for: task.id))
        try mac.sync()
        try phone.sync()
        precondition(mac.store.setTaskMarkdown(b, for: task.id))
        try mac.sync()
        try phone.sync(duringRead: { precondition(phone.store.setTaskMarkdown(a, for: task.id)) })
        precondition(read(phone).taskMarkdown == expected)
        try phone.sync()
        try mac.sync()
        precondition(read(mac).taskMarkdown == expected && mac.store.records.count == 2)
        // Simulate two iCloud replicas that cannot see each other's writes
        // until *after* both have published locally. Use only the test folder.
        precondition(mac.store.setTaskMarkdown(body, for: task.id))
        try mac.sync()
        try phone.sync()
        try mac.sync()
        let before = try Data(contentsOf: mac.snapshot)
        precondition(mac.store.setTaskMarkdown(a, for: task.id))
        precondition(phone.store.setTaskMarkdown(b, for: task.id))
        try mac.sync()
        let isolated = try Data(contentsOf: mac.snapshot)
        try before.write(to: mac.snapshot, options: .atomic)
        try phone.sync()
        try phone.sync()
        try isolated.write(to: mac.snapshot, options: .atomic)
        try mac.sync()
        try phone.sync()
        try mac.sync()
        precondition(read(mac).taskMarkdown == expected && read(phone) == read(mac))
        precondition(mac.store.records.count == 2)
        for device in [mac, phone] {
            let files = try FileManager.default.contentsOfDirectory(atPath: device.store.localDirectory.path)
            precondition(!files.contains(where: { $0.hasPrefix("edit-bases-") }))
        }
        for kind in [CaptureKind.thought, .article] {
            let source = "并行记录\n" + body
            let note = phone.store.add("并行记录", kindOverride: kind, formattedBody: ("并行记录", body),
                                       quickMemoText: kind == .thought ? source : nil)!
            try phone.sync()
            try mac.sync()
            func save(_ device: Device, _ markdown: String) {
                var local = device.store.records.first { $0.id == note.id }!
                local.noteMarkdown = markdown
                if kind == .thought {
                    local.quickMemoText = "并行记录\n" + markdown
                    local.updatedAt = local.updatedAt.addingTimeInterval(1)
                    precondition(device.store.saveQuickMemo(local))
                } else {
                    precondition(device.store.update(local))
                }
            }
            save(mac, a)
            save(phone, b)
            try phone.sync()
            try mac.sync()
            try phone.sync()
            for device in [mac, phone] {
                let item = device.store.records.first { $0.id == note.id }!
                precondition(item.category == note.category)
                if kind == .thought { precondition(item.unifiedNoteText == "并行记录\n" + expected) }
                else { precondition(item.noteBody == expected) }
            }
        }
        var left = task, right = task
        left.taskMarkdown = a
        right.completed = true
        right.taskCompletedAt = Date()
        right.attachment = .files([x])
        let combined = CaptureEdits.combine(base: task, local: left, remote: right)
        precondition(combined?.taskMarkdown == a && combined?.completed == true && combined?.attachment == right.attachment)
        right.taskMarkdown = body.replacingOccurrences(of: "甲", with: "不同改动")
        precondition(CaptureEdits.combine(base: task, local: left, remote: right) == nil)
        print("PASS notes, favorites, simultaneous completion, attachment and description changes")
        print("PASS delayed iCloud snapshot delivery after two independent offline writes")
        print("PASS concurrent Markdown edits, conflict copy, files, replay and edits during exchange")
    }

    static func diarySync(_ root: URL) throws {
        let phone = Device(root, "phone")
        let mac = Device(root, "mac")
        let item = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: "2026-12-12", section: "生活", minute: 602, sentence: "晚饭后散步。")
        let clip = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: item.day, section: "工作", minute: 604,
            sentence: "我负责整理报价", source: "全天记录", suggestedTask: true)
        let stop = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: item.day, section: "生活", minute: 596,
            sentence: "在公园附近停留了约 15 分钟。", source: "地点停留",
            visit: .init(place: "公园", minutes: 15, cell: .init(latitudeHundredths: 3066, longitudeHundredths: 10406)))
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(Data(), forKey: "recordsSync.folderBookmark")
        let local = CaptureFolderSync(store: phone.store, preferences: prefs)
        try local.appendDiary(item)
        try local.appendDiary(item)
        try local.appendDiary(clip)
        try local.appendDiary(stop)
        let reopened = CaptureFolderSync(store: phone.store, preferences: prefs)
        precondition(reopened.pendingDiary == [item, clip, stop])
        _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil, diaryAdditions: reopened.pendingDiary)
        // Reloading a phone without a queue must not clear an unacknowledged contribution.
        _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil)
        let result = try mac.exchange.exchange(mac.document, localBrowseCatalog: CaptureBrowseCatalog())
        precondition(result.diaryAdditions == [item, clip, stop])
        let report = DayRecordingPresence(session: UUID(), phase: .recording, start: Date(timeIntervalSinceNow: -60),
                                          updated: Date(), elapsed: 60)
        let booked = [UUID(): Date(timeIntervalSince1970: 1_900_000_000)]
        _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil, recordingPresence: report, phoneAlerts: booked)
        let onMac = try mac.exchange.exchange(mac.document, localBrowseCatalog: CaptureBrowseCatalog())
        precondition(onMac.recordingPresence == report && onMac.diaryAdditions == result.diaryAdditions)
        precondition(onMac.phoneAlerts == booked)
        _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil, recordingPresence: report, phoneAlerts: [:])
        let cancelled = try mac.exchange.exchange(mac.document, localBrowseCatalog: CaptureBrowseCatalog())
        precondition(cancelled.phoneAlerts.isEmpty)
        let later = report.updated.addingTimeInterval(160)
        precondition(report.stale(at: later) && report.seconds(at: later) == 60)
        let ended = DayRecordingPresence(session: report.session, phase: .ended, start: report.start,
                                         updated: Date(), elapsed: 61)
        _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil, recordingPresence: ended)
        let stopped = try mac.exchange.exchange(mac.document, localBrowseCatalog: CaptureBrowseCatalog())
        precondition(stopped.recordingPresence == ended && !ended.visible(at: Date()) && !report.newer(than: ended))
        print("PASS status-only watch presence, stale duration freezes, stop supersedes active, diary unchanged")
        var catalog = CaptureBrowseCatalog()
        catalog.diary = [item.day: [stop.line, item.line, clip.line], "2026-12-11": []]
        catalog.diaryStatus = ["2026-12-11": .init(waitingForWeChat: true, waitingForFeishu: false, latestWeChatDay: "2026-12-10")]
        catalog.diaryReceipts = [item.id, clip.id, stop.id]
        try mac.sync(catalog)
        let received = try phone.sync()
        precondition(received?.diaryStatus == catalog.diaryStatus && received?.diary?["2026-12-11"]?.isEmpty == true)
        precondition(received?.diaryReceipts == [item.id, clip.id, stop.id] && received?.diary?[item.day] == [stop.line, item.line, clip.line])
        let cleared = try mac.exchange.exchange(mac.document, localBrowseCatalog: catalog)
        precondition(cleared.diaryAdditions.isEmpty)
        print("PASS persistent mobile journal queue, delivery, and acknowledgement")
    }

    static func liveDiarySync(_ root: URL) async throws {
        let one = UUID().uuidString, two = UUID().uuidString
        let first = UserDefaults(suiteName: one)!, second = UserDefaults(suiteName: two)!
        defer { first.removePersistentDomain(forName: one); second.removePersistentDomain(forName: two) }
        let a = Device(root, "mobile"), b = Device(root, "desktop")
        let folder = a.exchange.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mobile = CaptureFolderSync(store: a.store, preferences: first)
        var catalog = CaptureBrowseCatalog()
        let desktop = CaptureFolderSync(store: b.store, preferences: second, localBrowseCatalog: { catalog })
        let extra = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: "2026-12-10", section: "生活", minute: 581, sentence: "在公园附近停留了约 20 分钟。", source: "地点停留")
        var received = 0
        desktop.acceptDiary = { item in
            precondition(extra == item)
            received += 1
            catalog.diary = [item.day: [item.line], "2026-12-11": []]
        catalog.diaryStatus = ["2026-12-11": .init(waitingForWeChat: true, waitingForFeishu: false, latestWeChatDay: "2026-12-10")]
            catalog.diaryReceipts = [item.id]
            return true
        }
        try mobile.appendDiary(extra)
        let offline = CaptureFolderSync(store: a.store, preferences: first)
        precondition(offline.pendingDiary == [extra] && offline.diaryScope == nil)
        mobile.connect(to: folder)
        precondition(mobile.pendingDiary == [extra])
        try mobile.appendDiary(extra)
        await mobile.flushPendingChanges()
        precondition(mobile.pendingDiary == [extra])
        desktop.connect(to: folder)
        await desktop.flushPendingChanges()
        precondition(received == 1)
        mobile.syncNow()
        await mobile.flushPendingChanges()
        precondition(mobile.browseCatalog?.diary?[extra.day] == [extra.line])
        precondition(mobile.pendingDiary.isEmpty)
        desktop.syncNow()
        await desktop.flushPendingChanges()
        precondition(received == 1)
        let restarted = CaptureFolderSync(store: a.store, preferences: first)
        precondition(restarted.pendingDiary.isEmpty && restarted.browseCatalog?.diary?[extra.day] == [extra.line])
        let remove = CaptureBrowseCatalog.DiaryAddition.removal(day: extra.day, id: extra.id)
        desktop.acceptDiary = { change in
            precondition(change == remove)
            received += 1
            catalog.diary?[change.day] = []
            catalog.diaryRemovals = [extra.day: [extra.id]]
            catalog.diaryReceipts?.insert(change.id)
            return true
        }
        try mobile.appendDiary(remove)
        try mobile.appendDiary(remove)
        await mobile.flushPendingChanges()
        precondition(mobile.pendingDiary == [remove])
        desktop.syncNow()
        await desktop.flushPendingChanges()
        mobile.syncNow()
        await mobile.flushPendingChanges()
        precondition(received == 2 && mobile.pendingDiary.isEmpty)
        let reloaded = CaptureFolderSync(store: a.store, preferences: first)
        precondition(reloaded.browseCatalog?.diary?[extra.day] == [])
        precondition(reloaded.browseCatalog?.diaryRemovals?[extra.day] == [extra.id])
        precondition(reloaded.browseCatalog?.diaryReceipts == [extra.id, remove.id])
        print("PASS single diary removal, retained receipt and cache reload")
        mobile.disconnect()
        desktop.disconnect()
        print("PASS live diary synchronization with acknowledgements, cache reload and no duplicate")
    }

    static func verifyConnection(_ root: URL) async throws {
        let one = UUID().uuidString, two = UUID().uuidString
        let first = UserDefaults(suiteName: one)!, second = UserDefaults(suiteName: two)!
        defer { first.removePersistentDomain(forName: one); second.removePersistentDomain(forName: two) }
        let phone = Device(root, "phone"), mac = Device(root, "desktop")
        let folder = phone.exchange.folder
        let internalFolder = CaptureFolderExchange.snapshotDirectory(in: folder)
        let assets = internalFolder.appendingPathComponent("附件")
        let files = FileManager.default
        try files.createDirectory(at: assets, withIntermediateDirectories: true)
        let mobile = CaptureFolderSync(store: phone.store, preferences: first)
        let desktop = CaptureFolderSync(store: mac.store, preferences: second, localBrowseCatalog: { .init() })
        for wrongFolder in [internalFolder, assets] {
            mobile.connect(to: wrongFolder)
            guard case .failed = mobile.state else { preconditionFailure("内部目录不应允许连接") }
            precondition(mobile.folderName == nil && mobile.diaryScope == nil)
            precondition(!files.fileExists(atPath: CaptureFolderExchange.snapshotDirectory(in: wrongFolder).path))
        }
        let memo = phone.store.add("模拟手机笔记", kindOverride: .thought)!
        mobile.connect(to: folder)
        await mobile.flushPendingChanges()
        precondition(mobile.connectionSummary == "等待 Mac" && mobile.transfer.verificationStarted != nil)
        let anotherPhone = Device(root, "other-mobile")
        try anotherPhone.sync()
        mobile.syncNow()
        await mobile.flushPendingChanges()
        precondition(mobile.hasPeerSnapshot == true && !mobile.transfer.readCounterpart && !mobile.transfer.receivedReply)
        desktop.connect(to: folder)
        await desktop.flushPendingChanges()
        precondition(desktop.transfer.readCounterpart && !desktop.transfer.receivedReply)
        precondition(mac.store.records.first?.id == memo.id)
        mobile.syncNow()
        await mobile.flushPendingChanges()
        precondition(mobile.transfer.receivedReply && !desktop.transfer.receivedReply)
        desktop.syncNow()
        await desktop.flushPendingChanges()
        precondition(desktop.transfer.receivedReply)
        let restarted = CaptureFolderSync(store: phone.store, preferences: first)
        restarted.syncNow()
        await restarted.flushPendingChanges()
        precondition(restarted.transfer.receivedReply)
        restarted.verifyConnection()
        await restarted.flushPendingChanges()
        precondition(!restarted.transfer.receivedReply, "先前的回执不能验证新的请求")
        desktop.syncNow()
        await desktop.flushPendingChanges()
        restarted.syncNow()
        await restarted.flushPendingChanges()
        precondition(restarted.transfer.receivedReply)
        let snapshots = try files.contentsOfDirectory(at: internalFolder, includingPropertiesForKeys: nil)
            .filter { CaptureFolderExchange.snapshotDevice(at: $0) != nil }
        let before = try snapshots.map { try Data(contentsOf: $0) }
        for sync in [desktop, restarted, desktop] {
            sync.syncNow()
            await sync.flushPendingChanges()
        }
        let after = try snapshots.map { try Data(contentsOf: $0) }
        precondition(before == after && mac.store.records.count == 1 && phone.store.records.count == 1)
        restarted.disconnect()
        precondition(restarted.transfer == .init() && restarted.connectionSummary == "仅本机")
        desktop.disconnect()
        print("PASS private folder selection, Mac ↔ iPhone setup, fresh replies, restart and idle file stability")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try largeLibrary(root.appendingPathComponent("large-library"))
        try concurrentEdits(root.appendingPathComponent("parallel"))
        try diarySync(root.appendingPathComponent("diary"))
        try await liveDiarySync(root.appendingPathComponent("diary-delivery"))
        try await verifyConnection(root.appendingPathComponent("fresh-connection"))
        insightModes()
        timeGroups()
        browseFilterPairs()
        try scheduledClocks(root.appendingPathComponent("clock"))
        try await liveWeekMoves(root.appendingPathComponent("week-delivery"))
        try sidebarSync(root.appendingPathComponent("sidebar"))
        try await mobileCreation(root.appendingPathComponent("mobile-creation"))
        try filingBoard(root.appendingPathComponent("filing-board"))
        for category in [CaptureCategory.idea, .collection] {
            try filing(root.appendingPathComponent("filing-" + category.rawValue), category: category)
        }
        let inputs = Device(root.appendingPathComponent("unfiled"), "test").store
        let dates = InboxSmartFilter.DateRanges(now: .now, calendar: .current)
        let origins: [CaptureOrigin] = [.watchVoice, .phoneShare, .phoneInput, .phoneClipboard, .macClipboard, .macQuick]
        for origin in origins {
            for kind in [CaptureKind.thought, .article] where origin != .watchVoice || kind == .thought {
                let item = inputs.add("测试录入 " + UUID().uuidString, kindOverride: kind,
                                      quickMemoText: origin == .watchVoice ? "测试录音" : nil, origin: origin)!
                let filter: InboxSmartFilter = kind == .thought ? .ideaUnsorted : .collectionUnsorted
                precondition(item.category == filter.category && item.topicAssignment?.topicID == nil)
                precondition(filter.matches(item, hasTopic: false, dates: dates))
                precondition(!filter.matches(item, hasTopic: true, dates: dates))
            }
        }
        print("PASS unfiled capture inputs")

        try edits(root.appendingPathComponent("edits"))
        try receiptIndex(root.appendingPathComponent("receipts"))
        try markdown(root.appendingPathComponent("markdown"))
        try lunarBirthday(root.appendingPathComponent("birthday"))
        try postpone(root.appendingPathComponent("postpone"))
        try purgeLifetime(root.appendingPathComponent("purge"))
        try attachments(root.appendingPathComponent("files"))
        try images(root.appendingPathComponent("images"))
        try await background(root.appendingPathComponent("background"))
        print("CaptureSyncFlow passed")
    }

    static func largeLibrary(_ root: URL) throws {
        let file = root.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        let now = Date()
        // Grow past the 8 MiB cache budget, keeping a one-record final page.
        let body = String(repeating: "上下文", count: 176) + "换行\n🌱 \"records\":[] / \\"
        let records = (0..<5121).map { index in
            Capture(id: UUID(), text: "第 \(index) 条", kind: .task, createdAt: now.addingTimeInterval(-Double(index)),
                    completed: false, updatedAt: now, taskMarkdown: body)
        }.sorted { $0.id < $1.id }
        func verify() throws {
            let decoded = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: file))
            precondition(decoded.records == store.folderSyncDocument!.records)
            precondition(decoded.deletions == store.collectionDeletions)
            precondition((decoded.recentDeletions ?? []).sorted { $0.deletedAt > $1.deletedAt } == store.recentlyDeleted)
        }
        precondition(store.importRecords(Array(records.prefix(513))) == 513)
        try verify()
        precondition(store.importRecords(Array(records.dropFirst(513))) == records.count - 513)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        precondition(size > 8 * 1024 * 1024)
        try verify()
        // A move arriving from another device need not bump the text clock.
        let base = store.folderSyncDocument!
        var moved = base
        moved.records[128].topicAssignment = .init(category: .task, topicID: "工作", changedAt: now)
        moved.records[511].attachment = .image(Data([8, 13, 23]))
        let accepted = try store.applyFolderSync(moved, since: base)
        precondition(accepted && store.folderSyncDocument == moved)
        try verify()
        let tail = records.last!.id
        precondition(store.delete(tail))
        try verify()
        precondition(store.restoreDeleted(tail))
        try verify()
        // Failed writes must leave both the live values and the page cache intact.
        let original = root.appendingPathComponent("before.json")
        let manager = FileManager.default
        try manager.moveItem(at: file, to: original)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        try Data([1]).write(to: file.appendingPathComponent("block-replace"))
        precondition(!store.setTaskMarkdown("不应落盘", for: records[127].id))
        try manager.removeItem(at: file)
        try manager.moveItem(at: original, to: file)
        try verify()
        precondition(store.setTaskMarkdown("另一页", for: records[410].id))
        try verify()
        precondition(store.deleteRecords([records[10].id, records[42].id]))
        try verify()
        precondition(store.purgeDeleted(Set(store.collectionDeletions.map(\.identity))))
        precondition(store.add("重回大库", kindOverride: .thought) != nil)
        try verify()
        let reopened = CaptureStore(fileURL: file)
        precondition(reopened.records == store.records && reopened.recentlyDeleted == store.recentlyDeleted)
        print("PASS large library atomic save, page compression, same-clock sync, boundary, delete, restore, failure, retry and reopen")
    }

    static func receiptIndex(_ root: URL) throws {
        let mac = Device(root, "mac"), phone = Device(root, "phone")
        let id = UUID()
        precondition(!phone.store.hasProcessed(id) && !phone.store.wasDeleted(id))
        let voice = phone.store.add("表端录入", id: id, kindOverride: .thought, origin: .watchVoice)!
        precondition(phone.store.hasProcessed(id) && !phone.store.wasDeleted(id))
        try phone.sync()
        try mac.sync()
        precondition(mac.store.hasProcessed(id) && !mac.store.wasDeleted(id))
        precondition(mac.store.delete(id))
        precondition(mac.store.hasProcessed(id) && mac.store.wasDeleted(id))
        try mac.sync()
        try phone.sync()
        precondition(phone.store.hasProcessed(id) && phone.store.wasDeleted(id))
        precondition(phone.store.importRecords([voice]) == 0)
        let other = mac.store.add("另一条", kindOverride: .thought)!
        precondition(mac.store.restoreDeleted(id) && mac.store.delete(other.id))
        // The active and deleted counts stay the same, but membership changes.
        try mac.sync()
        try phone.sync()
        precondition(phone.store.wasDeleted(other.id) && !phone.store.wasDeleted(id))
        precondition(phone.store.processedIDs == [id, other.id])
        precondition(phone.store.records.map(\.id) == [id])
        let revision = phone.store.recordsRevision
        try phone.sync()
        precondition(phone.store.recordsRevision == revision)
        print("PASS saved receipt membership, deletion, same-size swap, undo and idle replay")
    }

    static func filing(_ root: URL, category: CaptureCategory) throws {
        let mac = Device(root, "mac"), phone = Device(root, "phone")
        let note = category == .idea
        let owner = note ? phone : mac
        let peer = note ? mac : phone
        let store = owner.store
        let key = category.rawValue
        let topic = key + "-work"
        var catalog = CaptureBrowseCatalog(sections: [
            key: [.ungrouped(in: category, items: [.init(id: topic, name: "工作")])]
        ]).unifiedNotes
        func exchange() throws {
            try mac.sync(catalog)
            try phone.sync()
            try mac.sync(catalog)
            try phone.sync()
        }
        func records(_ device: Device) -> [UUID: Capture] {
            Dictionary(uniqueKeysWithValues: device.store.records.map { ($0.id, $0) })
        }
        let kind: CaptureKind = note ? .thought : .article
        let filed = store.add("工作讨论", kindOverride: kind)!
        let body = "- [ ] 核对 **方案**"
        let action = store.add("确认方案", link: note ? nil : URL(string: "https://example.org/plan"),
                               kindOverride: kind, formattedBody: ("确认方案", body),
                               quickMemoText: note ? "确认方案\n" + body : nil,
                               origin: note ? .watchVoice : .phoneShare)!
        let keep = store.add("参考资料", kindOverride: kind)!
        let duplicate = store.add("参考资料", kindOverride: kind)!
        let discarded = store.add("手动清理一条旧摘录", kindOverride: kind)!
        let unchecked = store.add("不参与整理", kindOverride: kind)!
        try exchange()
        let decisions: [UUID: FilingDecision] = [
            filed.id: .topic(topic), action.id: .task, duplicate.id: .trash(keeping: keep.id), discarded.id: .trash(keeping: nil)
        ]
        func reject(_ choices: [UUID: FilingDecision], _ preview: [UUID: Capture]) {
            let before = owner.document
            let revision = store.recordsRevision
            precondition(!store.filePreview(choices, category: category, preview: preview, catalog: catalog))
            precondition(store.recordsRevision == revision && owner.document == before)
            precondition(store.recentlyDeleted.isEmpty && store.filingReceipts[category] == nil)
            store.clearError()
        }

        // A remote edit to either a selected item or its unselected duplicate reference
        // must invalidate the entire preview, even if the remaining decisions are valid.
        for id in [action.id, keep.id, duplicate.id, discarded.id, filed.id] {
            let stale = records(owner)
            var edited = records(peer)[id]!
            edited.noteMarkdown = "另一端的补充：" + body
            precondition(peer.store.update(edited))
            try exchange()
            reject(decisions, stale)
        }
        let preview = records(owner)
        reject(decisions.merging([filed.id: .topic("missing")]) { _, new in new }, preview)
        reject(decisions.merging([keep.id: .trash(keeping: duplicate.id)]) { _, new in new }, preview)
        reject(decisions.merging([keep.id: .trash(keeping: nil)]) { _, new in new }, preview)
        let revision = store.recordsRevision
        precondition(store.filePreview(decisions, category: category, preview: preview, catalog: catalog))
        let receipt = store.filingReceipts[category]!
        precondition(store.recordsRevision == revision + 1 && receipt.count == decisions.count)
        // Mirror the Mac adopting the filing assignment in its catalog.
        catalog.memberships[key] = [filed.id.uuidString: topic]
        catalog.membershipDates = [key: [filed.id.uuidString: receipt.assignments[filed.id]!.changedAt]]
        try exchange()
        for device in [owner, peer] {
            let saved = records(device)
            precondition(catalog.topicID(for: saved[filed.id]!) == topic)
            precondition(saved[action.id]?.category == .task && saved[action.id]?.taskMarkdown == preview[action.id]?.noteMarkdown)
            for id in [duplicate.id, discarded.id] {
                precondition(saved[id] == nil && device.store.recentlyDeleted.first { $0.id == id }?.record == preview[id])
            }
            precondition(Set(device.document.deletions.map(\.id)) == [duplicate.id, discarded.id] && device.document.recentDeletions == nil)
            precondition(saved[keep.id] == preview[keep.id] && saved[unchecked.id] == unchecked)
        }
        let beforeUndo = store.recordsRevision
        precondition(store.undoFiling(receipt, catalog: catalog))
        precondition(store.recordsRevision == beforeUndo + 1 && store.filingReceipts[category] == nil)
        precondition(!store.undoFiling(receipt, catalog: catalog))
        try exchange()
        for device in [owner, peer] {
            let restored = records(device)
            precondition(restored.count == preview.count && device.document.deletions.isEmpty && device.store.recentlyDeleted.isEmpty)
            for (id, original) in preview {
                var item = restored[id]!
                precondition(catalog.topicID(for: item) == nil)
                // Only conflict-resolution clocks and the explicit removal of a topic differ.
                item.updatedAt = original.updatedAt
                if id == filed.id { item.topicAssignment = nil }
                precondition(item == original)
            }
        }

        // A later task edit must block the whole undo, including unfiling and restoring trash.
        precondition(store.filePreview(decisions, category: category, preview: records(owner), catalog: catalog))
        let next = store.filingReceipts[category]!
        try exchange()
        precondition(peer.store.setTaskMarkdown("后续修改", for: action.id))
        try exchange()
        let beforeConflict = owner.document
        precondition(!store.undoFiling(next, catalog: catalog) && owner.document == beforeConflict)
        precondition(records(owner)[action.id]?.taskMarkdown == "后续修改" && store.wasDeleted(duplicate.id))
        print("PASS \(key) mixed filing, stale preview, two-device sync, atomic undo and conflict protection")
    }

    static func filingBoard(_ root: URL) throws {
        for category in CaptureCategory.filingDestinations {
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let device = Device(root, category.rawValue)
            let store = device.store
            let desktop = category == .collection
            var catalog = CaptureBrowseCatalog().unifiedNotes
            let sync = desktop
                ? CaptureFolderSync(store: store, preferences: defaults, localBrowseCatalog: { catalog })
                : CaptureFolderSync(store: store, preferences: defaults)
            let kind: CaptureKind = desktop ? .article : category == .task ? .task : .thought
            let first = store.add("第一条", kindOverride: kind)!
            let second = store.add("第二条", kindOverride: kind)!
            let discarded = store.add("第三条，手动删除", kindOverride: kind)!
            let a = try sync.draftFilingTopic("  计划  ", in: category, pending: [])
            let b = try sync.draftFilingTopic("阅读", in: category, pending: [a])
            let empty = try sync.draftFilingTopic("已拖空", in: category, pending: [a,b])
            let queue = store.localDirectory.appendingPathComponent("sidebar-inbox-local.json")
            precondition(a.name == "计划" && !sync.insightCatalog.containsTopic(a.id.uuidString, in: category))
            precondition(!FileManager.default.fileExists(atPath: queue.path))
            do {
                _ = try sync.draftFilingTopic("计划", in: category, pending: [a,b])
                preconditionFailure("Duplicate draft name accepted")
            } catch SidebarAddition.Issue.duplicateTopic {}

            let actions: [UUID: FilingDecision] = [first.id: .topic(a.id.uuidString), second.id: .topic(b.id.uuidString),
                                                   discarded.id: .trash(keeping: nil)]
            let snapshot = [first.id: first, second.id: second, discarded.id: discarded]
            let revision = store.recordsRevision
            func submit(_ preview: [UUID: Capture]) throws {
                try sync.fileBoard(actions, category: category, preview: preview, additions: [a, b, empty])
            }
            var stale = snapshot
            stale[second.id]?.updatedAt = .distantPast
            sync.acceptSidebar = { _ in preconditionFailure("Created a topic for stale records") }
            do { try submit(stale); preconditionFailure("Accepted a stale board") } catch {}
            precondition(!FileManager.default.fileExists(atPath: queue.path))
            if desktop {
                sync.acceptSidebar = { _ in false }
                do { try submit(snapshot); preconditionFailure("Saved records without new topics") } catch {}
                sync.acceptSidebar = { entries in
                    SidebarAddition.apply(entries, to: &catalog.sections)
                    return true
                }
            }
            precondition(store.recordsRevision == revision && store.filingReceipts[category] == nil)
            try submit(snapshot)
            precondition(sync.publishFiling() && store.recordsRevision == revision + 1)
            let persisted = desktop ? catalog : CaptureFolderSync(store: store, preferences: defaults).insightCatalog
            precondition(!persisted.containsTopic(empty.id.uuidString, in: category))
            for record in store.records {
                let topic = record.id == first.id ? a : b
                precondition(persisted.topicID(for: record) == topic.id.uuidString)
            }
            let receipt = store.filingReceipts[category]!
            precondition(store.recentlyDeleted.first?.record == discarded && store.wasDeleted(discarded.id))
            precondition(receipt.count == 3 && store.undoFiling(receipt, catalog: persisted))
            precondition(store.recentlyDeleted.isEmpty && Set(store.records.map(\.id)) == Set(snapshot.keys))
            precondition(store.records.allSatisfy { persisted.topicID(for: $0) == nil })
        }
        print("PASS filing board drafts, conflicts, mobile queue, desktop acceptance and undo")
    }

    static func mobileCreation(_ root: URL) async throws {
        let phone = Device(root, "phone"), mac = Device(root, "mac")
        let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func rejected(_ operation: () throws -> String) throws {
            do { _ = try operation(); preconditionFailure("Accepted an invalid sidebar addition") }
            catch is SidebarAddition.Issue {}
        }
        let offline = CaptureFolderSync(store: phone.store, preferences: defaults)
        try rejected { try offline.createSidebarSection(" \n ", in: .task) }
        try rejected { try offline.createSidebarTopic("X", in: .collection, sectionID: "collection.types") }
        try rejected { try offline.createSidebarTopic("X", in: .task, sectionID: "task.overview") }
        try rejected { try offline.createSidebarTopic("X", in: .task, sectionID: "task.unfiled") }
        let first = try offline.createSidebarTopic(" 阅读 ", in: .collection, sectionID: nil)
        let section = try offline.createSidebarSection("工作", in: .idea)
        try rejected { try offline.createSidebarSection(" 工作 ", in: .idea) }
        try rejected { try offline.createSidebarTopic("项目", in: .task, sectionID: section) }
        let topic = try offline.createSidebarTopic("Roadmap", in: .idea, sectionID: section)
        try rejected { try offline.createSidebarTopic("roadmap", in: .idea, sectionID: section) }
        let sync = CaptureFolderSync(store: phone.store, preferences: defaults)
        precondition(sync.browseCatalog?.sections["collection"]?[1].items == [
            .init(id: InboxSmartFilter.collectionUnsorted.rawValue, name: "待分类")
        ])
        precondition(sync.browseCatalog?.sections["collection"]?.last?.items == [.init(id: first, name: "阅读")])
        precondition(sync.browseCatalog?.containsTopic(topic, in: .idea) == true)

        // A failed migration must leave the offline catalog and selection usable.
        let queue = phone.store.localDirectory.appendingPathComponent("sidebar-inbox-local.json")
        let original = try Data(contentsOf: queue)
        try Data("bad queue".utf8).write(to: queue, options: .atomic)
        sync.connect(to: phone.exchange.folder)
        guard case .failed = sync.state else { preconditionFailure("Corrupt pending rows were ignored") }
        precondition(sync.folderName == nil && sync.browseCatalog?.containsTopic(topic, in: .idea) == true)
        try original.write(to: queue, options: .atomic)

        // Use a stale desktop snapshot and edit again while the read is in progress.
        let old = CaptureBrowseCatalog().unifiedNotes
        try mac.sync(old)
        sync.connect(to: phone.exchange.folder)
        let look = TopicAppearance(icon: "book", color: "teal")
        let extra = try sync.createSidebarTopic("计划", in: .idea, sectionID: section, appearance: look)
        let originalTopic = sync.browseCatalog!.sections["idea"]!.last!.items.first { $0.id == topic }!
        try sync.styleSidebarTopic(originalTopic, in: .idea, look: .init(icon: "star", color: "orange"))
        precondition(sync.reorderSidebar(extra, in: .idea, section: section, before: topic))
        await sync.flushPendingChanges()
        let observed = try mac.exchange.exchange(mac.document, localBrowseCatalog: old)
        precondition(observed.sidebarAdditions.count == 5)
        var catalog = old
        SidebarAddition.apply(observed.sidebarAdditions.reversed(), to: &catalog.sections)
        catalog.mergeOrders(observed.browseCatalog?.sidebarOrders ?? [:])
        catalog.sidebarReceipts = Set(observed.sidebarAdditions.map(\.id))
        let styled = catalog.sections["idea"]!.last!.items
        precondition(styled.first?.appearance == look && styled.last?.symbol == "star")
        let reset = TopicAppearance().saved(after: styled.last?.appearance)!
        let index = catalog.sections["idea"]!.count - 1
        catalog.sections["idea"]![index].items[1].appearance = reset
        SidebarAddition.apply(observed.sidebarAdditions, to: &catalog.sections)
        precondition(catalog.sections["idea"]!.last?.items.last?.appearance == reset)
        try mac.sync(catalog)
        sync.syncNow()
        await sync.flushPendingChanges()
        precondition(sync.browseCatalog?.sections["idea"]?.last?.items.map(\.id) == [extra, topic])
        precondition(sync.browseCatalog?.sections["idea"]?.last?.items.last?.appearance == reset)
        precondition(sync.browseCatalog?.sections["idea"]?.last?.items.first?.appearance == look)
        print("PASS topic style creation, simultaneous reorder, offline edit, replay and desktop reset")
        let delivered = try mac.exchange.exchange(mac.document, localBrowseCatalog: catalog)
        precondition(delivered.sidebarAdditions.isEmpty)

        let local = try sync.createSidebarSection("保持本地", in: .task)
        sync.disconnect()
        let other = root.appendingPathComponent("different")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        sync.connect(to: other)
        await sync.flushPendingChanges()
        precondition(sync.browseCatalog?.sections["task"]?.contains { $0.id == local } != true)
        sync.connect(to: phone.exchange.folder)
        await sync.flushPendingChanges()
        precondition(sync.browseCatalog?.sections["task"]?.contains { $0.id == local } == true)
        sync.disconnect()
        print("PASS offline sidebar creation, validation, stale catalog, pending reorder, receipt and folder isolation")
    }

    static func sidebarSync(_ root: URL) throws {
        let mac = Device(root, "mac"), phone = Device(root, "phone")
        var catalog = CaptureBrowseCatalog().unifiedNotes
        for kind in CaptureCategory.filingDestinations {
            let key = kind.rawValue
            var groups = catalog.sections[key]!
            let unfiled = InboxSmartFilter(rawValue: key + ".unsorted")!
            let unfiledID = unfiled.rawValue
            precondition(unfiled.isUnsorted && unfiled.title == "待分类")
            let standalone = groups[1]
            precondition(groups[0].isOverview && standalone.isPinned && standalone.isHeaderless && standalone.reserved)
            precondition(standalone.items.map(\.id) == [unfiledID] && !standalone.collapsed)
            precondition(groups.flatMap(\.items).filter { $0.smart?.isUnsorted == true }.count == 1)
            precondition(!catalog.containsTopic(unfiledID, in: kind))
            precondition(InboxSmartFilter.timeOptions(for: kind, selection: unfiledID) ==
                         InboxSmartFilter.timeOptions(for: kind, selection: "custom"))

            // Older clients put the row in Overview for notes and bookmarks,
            // and did not know about the task row. Preserve their custom order.
            var legacy = groups.filter { !$0.isUnfiledSection }
            legacy[0].items.swapAt(0, 1)
            legacy[legacy.count - 1].items = [.init(id: "legacy", name: "旧分类")]
            if kind != .task { legacy[0].items.insert(.init(id: unfiledID, name: "待整理"), at: 1) }
            let migrated = InboxClassificationSection.standard(legacy, kind)
            precondition(migrated[0].items == legacy[0].items.filter { $0.id != unfiledID })
            precondition(migrated[1] == standalone && migrated.last?.items.map(\.id) == ["legacy"])
            precondition(SidebarOrder(legacy).applying(to: migrated) == migrated)
            precondition(InboxClassificationSection.standard(migrated, kind) == migrated)

            // The previous release allowed filing the row inside a collapsed folder.
            // Its old order must not hide it again on the next phone → Mac sync.
            var nested = migrated.filter { !$0.isUnfiledSection }
            for i in nested.indices { nested[i].collapsed = true }
            nested[nested.count - 1].items.append(standalone.items[0])
            let visible = InboxClassificationSection.standard(nested, kind)
            precondition(visible.filter { !$0.collapsed } == [standalone])
            precondition(visible.flatMap(\.items).filter { $0.id == unfiledID }.count == 1)
            precondition(SidebarOrder(nested).applying(to: visible) == visible)
            precondition(visible.last?.items.map(\.id) == ["legacy"])
            let overview = groups[0].id
            let first = groups[0].items[0].id
            let second = groups[0].items[1].id
            groups += [.init(id: "a", name: "A", items: [.init(id: "x", name: "X")]),
                       .init(id: "b", name: "B", items: [])]
            catalog.sections[key] = groups
            try mac.sync(catalog)
            precondition(!SidebarOrder.move(first, section: "b", before: nil, in: &groups))
            precondition(!SidebarOrder.move("x", section: overview, before: nil, in: &groups))
            precondition(!SidebarOrder.move(unfiledID, section: overview, before: nil, in: &groups))
            precondition(!SidebarOrder.move(overview, section: nil, before: nil, in: &groups))
            precondition(SidebarOrder.move(second, section: overview, before: first, in: &groups))
            precondition(SidebarOrder.move("b", section: nil, before: "a", in: &groups))
            precondition(SidebarOrder.move("x", section: "b", before: nil, in: &groups))
            precondition(!SidebarOrder.move(unfiledID, section: "b", before: nil, in: &groups))
            precondition(!SidebarOrder.move("x", section: standalone.id, before: nil, in: &groups))
            precondition(!SidebarOrder.move(standalone.id, section: nil, before: nil, in: &groups))
            precondition(!SidebarOrder.move("a", section: nil, before: standalone.id, in: &groups))
            precondition(groups[1] == standalone && groups.first { $0.id == "b" }?.items.map(\.id) == ["x"])
            let order = SidebarOrder(groups)
            _ = try phone.exchange.exchange(phone.document, localBrowseCatalog: nil, mobileOrders: [key: order])
            catalog.sections[key]?.append(.init(id: "c", name: "C", items: []))
            catalog = try mac.sync(catalog)!.unifiedNotes
            groups.append(.init(id: "c", name: "C", items: []))
            precondition(catalog.sections[key] == groups)
            precondition(SidebarOrder.move(first, section: overview, before: second, in: &groups))
            precondition(groups[1] == standalone)
            catalog.mergeOrders([key: SidebarOrder(groups, after: order)])
            try mac.sync(catalog)
            let result = try phone.sync()?.unifiedNotes
            precondition(result?.sections[key] == groups)
        }
        print("PASS phone → Mac → phone order, stale updates, concurrent additions and protected filters")
    }

    static func insightModes() {
        for filter in InboxSmartFilter.allCases {
            let page = ContextInsightRequest(title: filter.title, category: filter.category, filter: filter, records: [])
            precondition((page.previewLabel == "智能分类") == filter.isUnsorted)
            for local in [true, false] {
                let questions = page.suggestedQuestions(local: local)
                precondition(page.isEmpty && questions.isEmpty)
            }
            if filter == .taskOverdue { precondition(page.mode == .priority && page.previewLabel.contains("逾期")) }
        }
        let journal = ContextInsightRequest(title: "今天", days: [:])
        precondition(journal.previewLabel == "回顾日记" && journal.category == nil)
        let now = Date()
        func sample(_ text: String, _ kind: CaptureKind = .thought) -> Capture {
            Capture(id: UUID(), text: text, kind: kind, link: nil, createdAt: now, dueDate: nil, completed: false, updatedAt: now)
        }
        var catalog = CaptureBrowseCatalog().unifiedNotes
        catalog.sections["idea", default: []].append(.init(id: "custom", name: "分区", items: [.init(id: "sample", name: "产品与设计")]))
        let launch = sample("和设计师确认了新版上线时间")
        let selection = ContextInsightRequest(title: "搜索", category: .idea, filter: nil,
                                              records: [launch, sample("其他模块", .task)])
        for local in [true, false] {
            let questions = selection.suggestedQuestions(local: local)
            precondition(questions.count == 2 && questions[0] == "关于「新版上线时间」，当时是怎么安排的？")
            precondition(questions[1] == "有多少条笔记？")
        }
        let link = sample("https://example.org/?token=private", .article)
        let bookmarks = ContextInsightRequest(title: "收藏", category: .collection, filter: nil, records: [link])
        precondition(!bookmarks.suggestedQuestions(local: true).joined().contains("private"))
        var task = sample("提交设计稿", .task)
        task.dueDate = now
        let due = ContextInsightRequest.recordQuestions([task], category: .task, filter: .taskToday, local: true)
        precondition(due.first?.contains("提交设计稿") == true && due.first?.contains("到期") == true)
        task.completed = true
        let done = ContextInsightRequest.recordQuestions([task], category: .task, filter: .taskCompleted, local: true)
        precondition(done.first?.contains("状态") == true && done.last == "完成了多少项任务？")
        let note = sample("产品设计 · 用手表语音快速记录")
        let copy = sample(note.text)
        let action = sample("明天联系产品经理")
        var assigned = note
        assigned.topicAssignment = .init(category: .idea, topicID: "sample", changedAt: now)
        let organize = InsightAnalysis.build(.init(title: "待整理", category: .idea, filter: .ideaUnsorted,
                                                  records: [copy, action, sample(action.text), assigned]),
                                             catalog: catalog, examples: [assigned])
        precondition(organize.input.entries.count == 3)
        precondition(organize.output.choices[0].topic == 0 && organize.output.choices[0].confident)
        precondition(organize.output.choices[1].actionable && !organize.output.choices[1].confident)
        precondition(organize.output.choices[2].duplicate == 1 && !organize.output.choices[2].confident)
        let long = String(repeating: "前言", count: 500)
        precondition(!sample(long + "甲").sameFilingContent(as: sample(long + "乙")))
        var attached = copy
        attached.attachment = .image(Data([1]))
        precondition(!note.sameFilingContent(as: attached))
        let knowledge = InsightAnalysis.build(.init(title: "产品与设计", category: .idea, filter: nil,
                                                   records: [note, sample("产品设计 · 手机录音交互")]), catalog: catalog, examples: [])
        precondition(knowledge.input.mode == .knowledge && knowledge.output.sections.first?.references.count == 2)
        var tasks = (1...5).map { sample("任务 " + String($0), .task) }
        tasks[3].text = "紧急：提交方案"
        tasks[4].completed = true
        let priority = InsightAnalysis.build(.init(title: "今天", category: .task, filter: .taskToday, records: tasks),
                                             catalog: catalog, examples: [])
        precondition(priority.input.mode == .priority && priority.output.sections.count == 3)
        precondition(priority.output.sections.first?.references == [3] && priority.input.entries.count == 4)
        let days: [String: [CaptureBrowseCatalog.DiaryLine]] = [
            "2026-12-11": [.init(id: UUID(), time: nil, section: "工作", sentence: "讨论产品设计", sources: ["微信"], supplemental: false)],
            "2026-12-12": [.init(id: UUID(), time: nil, section: "工作", sentence: "复盘产品设计", sources: ["飞书"], supplemental: false)]
        ]
        let diary = ContextInsightRequest(title: "日记", days: days)
        precondition(diary.suggestedQuestions(local: true).first?.contains("复盘产品设计") == true)
        let review = InsightAnalysis.build(diary, catalog: catalog, examples: [])
        precondition(review.input.mode == .recap && review.output.sections.count >= 2)
        for report in [priority, review, knowledge] {
            precondition(report.output.sections.allSatisfy { section in
                !section.references.isEmpty && section.references.allSatisfy { report.input.entries.indices.contains($0) }
            })
        }
        print("PASS four insight modes, scoped evidence, duplicates and attachment protection")
    }

    static func browseFilterPairs() {
        for category in [CaptureCategory.task, .idea, .collection] {
            let folder = InboxClassificationItem(id: "design", name: "设计")
            let sections = InboxClassificationSection.standard([
                .init(id: "work", name: "工作", collapsed: true, items: [folder])
            ], category)
            let empty = BrowseFilterSelection(category: category, selection: nil, time: nil)
            precondition(empty == BrowseFilterSelection(category: category, selection: "module.all", time: .taskToday))
            precondition(empty.title(in: sections) == InboxSmartFilter.initial(for: category).title)
            for time in InboxSmartFilter.timeOptions(for: category, selection: nil) {
                let first = empty.choosingOverview(time)
                precondition(first.selection == time.rawValue && first.time == nil && first.title(in: sections) == time.title)
                for item in sections.filter({ !$0.isOverview }).flatMap(\.items) {
                    let second = empty.choosingTopic(item.id)
                    let pair = first.choosingTopic(item.id)
                    precondition(pair == second.choosingOverview(time))
                    precondition(pair.title(in: sections) == time.title + " · " + item.name)
                    precondition(pair.selection == item.id && pair.time == time)
                    precondition(pair == BrowseFilterSelection(category: category, selection: pair.selection, time: pair.time))
                    precondition(pair.choosingTopic(nil) == first && pair.choosingOverview(nil) == second)
                    precondition(pair.choosingTopic(folder.id).overview == time)
                    precondition(first.choosingOverview(nil) == empty && second.choosingTopic(nil) == empty)
                }
            }
        }
        print("PASS overview and folder intersections, both orders, independent clearing, collapsed folders and media")
    }

    static func timeGroups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 18))!
        func row(_ offset: Int) -> Capture {
            let day = calendar.date(byAdding: .day, value: offset, to: now)!
            return Capture(id: UUID(), text: "test", kind: .task, link: nil, createdAt: day,
                           dueDate: day, completed: false, updatedAt: now)
        }
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        let rows = [0,-1,-6,-7,-29,-30].map(row)
        let groups = QuickMemoPeriod.groups(rows.reversed(), now: now, calendar: calendar,
                                             separatesToday: true, separatesYesterday: true)
        precondition(groups.map { $0.records.count } == [1,1,1,2,1])
        precondition(groups.flatMap { $0.records } == rows)
        for (offset, expected) in [(-1,RecordTimeGroup.overdue),(0,.today),(1,.tomorrow),(2,.upcoming),(7,.upcoming),(8,.later)] {
            precondition(RecordTimeGroup.task(row(offset), dates: dates) == expected)
            precondition(InboxSmartFilter.taskNextSeven.matches(row(offset), hasTopic: false, dates: dates) == (1...7).contains(offset))
        }
        precondition(RecordTimeGroup.showsCompletionHistory(.task, selection: "task.completed", time: nil))
        precondition(RecordTimeGroup.showsCompletionHistory(.task, selection: "project", time: .taskCompleted))
        precondition(!RecordTimeGroup.showsCompletionHistory(.task, selection: "task.all", time: nil))
        let completed = [0, -1, -2, -6, -7].map { offset in
            var task = row(-offset)
            task.completed = true
            task.taskCompletedAt = calendar.date(byAdding: .day, value: offset, to: dates.today)
            return task
        }
        precondition(completed.map { RecordTimeGroup.task($0, dates: dates, completionHistory: true) } ==
                     [.completedToday, .completedYesterday, .completedWeek, .completedWeek, .completedEarlier])
        precondition(completed.allSatisfy { RecordTimeGroup.task($0, dates: dates) == .completed })
        var legacy = row(8)
        legacy.completed = true
        legacy.updatedAt = dates.yesterday.addingTimeInterval(1)
        precondition(RecordTimeGroup.task(legacy, dates: dates, completionHistory: true) == .completedYesterday)
        var latest = row(-10)
        latest.completed = true
        latest.taskCompletedAt = now
        let history = (Array(completed.reversed()) + [legacy, latest]).sorted(by: RecordTimeGroup.newestCompletionFirst)
        precondition(history == [latest, completed[0], legacy] + Array(completed.dropFirst()))
        let week = InboxSmartFilter.timeOptions(for: .idea, selection: "product").first { $0 == .memoWeek }!
        precondition(rows.filter { week.matches($0, hasTopic: true, dates: dates) }.count == 3)
        precondition(InboxSmartFilter.timeOptions(for: .collection, selection: "collection.web").contains(.collectionWeek))
        let catalog = CaptureBrowseCatalog().unifiedNotes
        precondition(catalog.unifiedNotes == catalog)
        precondition(catalog.sections["collection"]?.map { $0.name } == ["速览","待分类","类型","我的分类"])
        let keys = ["2025-12-26","2026-01-02","2026-01-03"]
        precondition(HistoryWindow.groups(keys, window: .week, now: now, calendar: calendar).flatMap { $0.days } == ["2026-01-03","2026-01-02"])
    }

    static func scheduledClocks(_ root: URL) throws {
        let phone = Device(root, "phone")
        let mac = Device(root, "mac")
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func date(_ offset: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            let day = cal.date(byAdding: .day, value: offset, to: today)!
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        let store = phone.store
        let input = store.add("明天 15:30 讨论方案", kindOverride: .task, taskRecurrence: .init(frequency: .daily))!
        precondition(input.dueDate == date(1, 15, 30) && input.deadlineSuffix == " 15:30")
        var legacy = input
        legacy.dueDate = date(1)
        precondition(legacy.workspaceDeadline?.date == input.dueDate)
        legacy.applyWorkspaceSchedule(date(2), recurrence: input.taskRecurrence)
        precondition(legacy.dueDate == date(2, 15, 30) && legacy.taskDisplayTitle == "讨论方案")
        precondition(store.rescheduleTask(input.id, to: date(1, 9, 5), precision: .time))
        precondition(store.rescheduleTask(input.id, to: date(2)))
        let changed = store.records.first!
        precondition(changed.dueDate == date(2, 9, 5) && changed.taskRecurrence == input.taskRecurrence)
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.first?.deadlineSuffix == " 09:05")
        mac.store.toggleCompleted(input.id, now: today, offerUndo: true)
        let next = mac.store.records.first { $0.id != input.id }!
        precondition(next.dueDate == date(3, 9, 5) && next.deadlinePrecision == .time)
        precondition(mac.store.undoTaskCompletion(mac.store.undoCompletion!) && mac.store.records.count == 1)
        precondition(mac.store.rescheduleTask(input.id, to: date(2), precision: .time))
        precondition(mac.store.records.first?.deadlineSuffix == " 00:00")
        precondition(mac.store.rescheduleTask(input.id, to: date(2), precision: .allDay))
        precondition(mac.store.records.first?.deadlineSuffix == "")
        let period = store.add("明天下午回电话", kindOverride: .task, taskRecurrence: .init(frequency: .daily))!
        store.toggleCompleted(period.id, now: today)
        precondition(store.records.contains { $0.id != period.id && $0.deadlineSuffix == " 下午" })
        let manual = store.add("不推断", kindOverride: .task, inferDueDate: false, fallbackDueDate: date(1, 20))!
        precondition(manual.dueDate == date(1) && manual.deadlinePrecision == .allDay)
        let fixed = store.add("指定时间", kindOverride: .task, inferDueDate: false, fallbackDueDate: date(2, 20),
                              fallbackPrecision: .time)!
        precondition(fixed.dueDate == date(2, 20) && fixed.deadlineSuffix == " 20:00")
        var edited = fixed
        edited.taskMarkdown = "另一端补充的内容"
        precondition(store.update(edited, preserveDueDate: true))
        let nextSchedule = TaskSchedule(date: date(3, 8, 10), precision: .time)
        precondition(store.applySchedule(nextSchedule, for: fixed.id, replacing: TaskSchedule(fixed)))
        precondition(!store.applySchedule(.init(date: nil), for: fixed.id, replacing: TaskSchedule(fixed)))
        let merged = store.records.first { $0.id == fixed.id }!
        precondition(merged.taskMarkdown == edited.taskMarkdown && TaskSchedule(merged) == nextSchedule)
        print("PASS concurrent edits keep body and reject a stale schedule")
        print("PASS inferred clock, legacy time, midnight, day part, recurrence, undo and two-store exchange")
    }

    static func lunarBirthday(_ root: URL) throws {
        let mac = Device(root, "mac"), phone = Device(root, "phone")
        let calendar = Calendar.current
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        let start = date(2026, 12, 10, 17, 30)
        let lunar = LunarAnniversary.from(start)
        let rule = TaskRecurrence(lunar: lunar)
        precondition(rule.label == "农历每年（冬月初二）")
        precondition(lunar.next(onOrAfter: start) == date(2026, 12, 10))
        let annual = TaskRecurrence(frequency: .yearly)
        precondition(!rule.hasSameCadence(as: annual))
        let legacy = try JSONDecoder().decode(TaskRecurrence.self, from: Data(#"{"frequency":"yearly","interval":1,"weekdays":[]}"#.utf8))
        precondition(legacy == annual && legacy.nextDate(scheduled: start, completed: start, anchor: start) == date(2027, 12, 10))
        let next = date(2027, 11, 29)
        precondition(rule.previewDates(after: start, in: date(2027, 11, 1)...date(2027, 12, 31), anchor: start) == [next])
        precondition(rule.nextDate(scheduled: start, completed: date(2028, 1, 1), anchor: start) == date(2028, 12, 17))
        var limited = rule
        limited.endDate = next
        precondition(limited.nextDate(scheduled: start, completed: start, anchor: start) == next)
        precondition(limited.nextDate(scheduled: next, completed: next, anchor: start) == nil)
        let leap = LunarAnniversary(month: 6, day: 1, isLeapMonth: true)
        precondition(leap.next(onOrAfter: date(2025, 6, 1)) == date(2025, 7, 25))
        precondition(leap.next(onOrAfter: date(2025, 7, 26)) == date(2026, 7, 14))
        let regular = LunarAnniversary(month: 6, day: 1)
        precondition(regular.next(onOrAfter: date(2025, 6, 26)) == date(2026, 7, 14))
        let last = LunarAnniversary(month: 12, day: 30)
        precondition(last.next(onOrAfter: date(2026, 1, 1)) == date(2026, 2, 16))
        precondition(last.next(onOrAfter: date(2030, 1, 1)) == date(2030, 2, 2))
        let birthday = mac.store.add("家人生日", kindOverride: .task)!
        let schedule = TaskSchedule(date: start, precision: .time, recurrence: rule, reminderMinutes: 30)
        precondition(mac.store.applySchedule(schedule, for: birthday.id, replacing: TaskSchedule(birthday)))
        try mac.sync()
        try phone.sync()
        precondition(TaskSchedule(phone.store.records.first!) == schedule)
        phone.store.toggleCompleted(birthday.id, now: start, offerUndo: true)
        let undo = phone.store.undoCompletion!
        let successor = phone.store.records.first { $0.id == undo.successorID }!
        precondition(successor.dueDate == date(2027, 11, 29, 17, 30) && successor.taskRecurrence == rule)
        precondition(TaskAlertPlan.make(successor, timedByDefault: false, now: start)?.fire == date(2027, 11, 29, 17))
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.contains { $0.id == successor.id && TaskSchedule($0) == TaskSchedule(successor) })
        precondition(phone.store.undoTaskCompletion(undo))
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.count == 1 && TaskSchedule(mac.store.records[0]) == schedule && !mac.store.records[0].completed)
        print("PASS lunar birthday, leap, short month, annual compatibility, preview, reminders, sync and undo")
    }

    static func postpone(_ root: URL) throws {
        let phone = Device(root, "phone"), mac = Device(root, "mac")
        let store = phone.store
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let previous = calendar.date(byAdding: .day, value: -12, to: today)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        func timed(_ day: Date) -> Date {
            calendar.date(bySettingHour: 15, minute: 35, second: 0, of: day)!
        }
        let rule = TaskRecurrence(frequency: .monthly)
        var first = store.add("每月回顾", kindOverride: .task, inferDueDate: false, fallbackDueDate: previous,
                              taskRecurrence: rule, formattedBody: ("每月回顾", "检查报告"), topicID: "work")!
        first.manualPrecision = .time
        first.dueDate = timed(previous)
        precondition(store.update(first, preserveDueDate: true))
        let second = store.add("整理材料", kindOverride: .task, inferDueDate: false, fallbackDueDate: previous)!
        let hidden = store.add("其他分类", kindOverride: .task, inferDueDate: false, fallbackDueDate: previous)!
        func saved(_ id: UUID) -> Capture { store.records.first { $0.id == id }! }
        func selection() -> [UUID: Date] { [first.id: saved(first.id).updatedAt, second.id: saved(second.id).updatedAt] }
        try phone.sync()
        try mac.sync()
        let batch = store.postponeOverdue(selection(), to: tomorrow)!
        precondition(batch.count == 2 && saved(first.id).dueDate == timed(tomorrow))
        precondition(saved(first.id).taskRecurrence == rule && saved(first.id).taskRecurrenceAnchor == previous)
        precondition(saved(first.id).taskMarkdown == "检查报告" && saved(first.id).topicAssignment == first.topicAssignment)
        precondition(saved(second.id).dueDate == tomorrow && saved(hidden.id) == hidden)
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.first { $0.id == first.id }?.dueDate == timed(tomorrow))
        precondition(store.undoPostponement(batch))
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.first { $0.id == first.id }?.dueDate == timed(previous))
        precondition(saved(second.id).dueDate == previous)
        let stale = selection()
        precondition(store.setTaskMarkdown("补充资料", for: second.id))
        precondition(store.postponeOverdue(stale, to: today) == nil && saved(first.id).dueDate == timed(previous))
        store.clearError()
        let next = store.postponeOverdue(selection(), to: today)!
        precondition(store.setTaskMarkdown("另一端刚编辑过", for: first.id))
        precondition(!store.undoPostponement(next) && saved(second.id).dueDate == today)
        precondition(saved(first.id).taskMarkdown == "另一端刚编辑过")
        store.clearError()
        precondition(store.rescheduleTask(first.id, to: tomorrow))
        precondition(saved(first.id).dueDate == timed(tomorrow) && saved(first.id).taskRecurrenceAnchor == previous)
        let before = saved(first.id)
        precondition(store.moveWeekTask(first.id, revision: before.updatedAt, to: tomorrow) == nil)
        precondition(store.moveWeekTask(first.id, revision: before.updatedAt, to: nil) == nil)
        let move = store.moveWeekTask(first.id, revision: before.updatedAt, to: today)!
        precondition(saved(first.id).dueDate == timed(today) && saved(first.id).taskRecurrence == rule)
        precondition(saved(first.id).taskRecurrenceAnchor == previous && saved(first.id).taskMarkdown == before.taskMarkdown)
        precondition(store.moveWeekTask(first.id, revision: before.updatedAt, to: previous) == nil)
        precondition(store.undoPostponement(move) && saved(first.id).dueDate == timed(tomorrow))
        let noDate = store.add("待安排", kindOverride: .task, inferDueDate: false)!
        let dragged = store.moveWeekTask(noDate.id, revision: noDate.updatedAt, to: today)!
        try phone.sync()
        try mac.sync()
        precondition(mac.store.records.first { $0.id == noDate.id }?.dueDate == today)
        precondition(store.undoPostponement(dragged) && saved(noDate.id).dueDate == nil)
        print("PASS weekly move, no-op, stale drag, protected recurrence, unscheduled, sync and undo")
        print("PASS scoped postponement, time and recurrence, sync, undo and stale edits")
    }

    static func markdown(_ root: URL) throws {
        let phone = Device(root, "phone"), mac = Device(root, "mac")
        let source = "| 任务 | 进度 |\n| :--- | ---: |\n| **验收** | ✅ 完成 |\n\n- [ ] 检查\n  - 保留缩进"
        let revised = source.replacingOccurrences(of: "完成", with: "编辑完成 \\| 已保存")
        for destination in [CaptureCategory.task, .idea, .collection] {
            // Old mobile drafts sometimes split the header into the title.
            let record = mac.store.add(source, kindOverride: .inbox,
                formattedBody: ("任务 | 进度", String(source.drop(while: { !$0.isNewline }))),
                quickMemoText: source)!
            try mac.sync()
            try phone.sync()
            let local = phone.store.records.first { $0.id == record.id }!
            precondition(local.quickMemoText == source)
            if destination == .idea {
                precondition(local.category == .idea && local.unifiedNoteText == source)
                var draft = local
                draft.quickMemoText = revised
                draft.noteMarkdown = revised
                draft.updatedAt = local.updatedAt.addingTimeInterval(1)
                precondition(phone.store.saveQuickMemo(draft))
                try phone.sync()
                try mac.sync()
                precondition(mac.store.records.first { $0.id == local.id }?.unifiedNoteText == revised)
                continue
            }
            precondition(phone.store.setCategory(destination, for: local.id))
            var edited = phone.store.records.first { $0.id == record.id }!
            precondition((destination == .task ? edited.taskMarkdown : edited.noteMarkdown) == source)
            if destination == .task { edited.taskMarkdown = revised }
            else { edited.noteMarkdown = revised }
            precondition(phone.store.update(edited))
            try phone.sync()
            try mac.sync()
            let saved = mac.store.records.first { $0.id == record.id }!
            precondition(saved.category == destination && saved.quickMemoText == nil)
            precondition((destination == .task ? saved.taskMarkdown : saved.noteMarkdown) == revised)
            precondition(mac.store.setCategory(.idea, for: saved.id))
            try mac.sync()
            try phone.sync()
            precondition(phone.store.records.first { $0.id == saved.id }?.unifiedNoteText == revised)
        }
        let list = "- [ ] 订票\n- [ ] 打包"
        var converted = mac.store.add(list, kindOverride: .thought, quickMemoText: list)!
        converted.changeCategory(to: .task)
        converted.changeCategory(to: .idea)
        precondition(converted.unifiedNoteText == list)
        converted.noteTitle = "行前准备"
        precondition(converted.unifiedNoteText == "行前准备\n" + list)
        let note = mac.store.add("标题", kindOverride: .thought, formattedBody: ("标题", source))!
        precondition(note.unifiedNoteText == "标题\n" + source)
        let voice = phone.store.add("手表", kindOverride: .thought, quickMemoText: "手表", origin: .watchVoice)!
        try phone.sync()
        try mac.sync()
        let received = mac.store.records.first { $0.id == voice.id }!
        let section = InboxClassificationSection(id: "memo.topics", name: "分类", items: [.init(id: "old", name: "旧分类")])
        let catalog = CaptureBrowseCatalog(sections: ["memo": [section]], memberships: ["memo": [note.id.uuidString: "old"]]).unifiedNotes
        precondition(catalog.unifiedNotes == catalog && catalog.topicID(for: note) == "old")
        precondition(received.category == .idea && received.origin == .watchVoice && catalog.topicID(for: received) == nil)
        precondition(InboxSmartFilter.ideaUnsorted.matches(received, hasTopic: false, dates: .init(now: .now, calendar: .current)))
        // A heading can contain more than one destination. One dedicated URL
        // field cannot reconstruct it after conversion, even when the title is intact.
        let links = "# [报价](https://example.org/price) 和 [清单](https://example.org/list)\n\n需要核对。"
        let legacy = mac.store.add(links, kindOverride: .thought, formattedBody: ("报价 和 清单", "\n需要核对。"), quickMemoText: links)!
        for destination: CaptureCategory in [.task, .collection] {
            var changed = legacy
            changed.changeCategory(to: destination)
            changed.changeCategory(to: .idea)
            precondition(changed.unifiedNoteText == links)
        }
        let undo = mac.store.convertNotesToTasks([legacy.id])!
        try mac.sync()
        try phone.sync()
        var copy = phone.store.records.first { $0.id == legacy.id }!
        precondition(copy.category == .task && copy.taskMarkdown == links)
        copy.changeCategory(to: .idea)
        precondition(copy.unifiedNoteText == links)
        precondition(mac.store.undoNoteConversion(undo))
        precondition(mac.store.records.first { $0.id == legacy.id }?.quickMemoText == links)
        print("PASS Markdown table, task list, memo filing and two-store sync")
    }

    static func edits(_ root: URL) throws {
        let a = Device(root, "a"), b = Device(root, "b")
        let catalog = CaptureBrowseCatalog(sections: ["idea": [.ungrouped(in: .idea, items: [
            .init(id: "one", name: "甲"), .init(id: "two", name: "乙")
        ])]])
        var note = a.store.add("alpha", kindOverride: .thought, topicID: "one")!
        let task = b.store.add("待办", kindOverride: .task)!
        try a.sync(catalog)
        let received = try b.sync()
        precondition(received == catalog)
        try a.sync(catalog) {
            note.text = "edited"
            precondition(a.store.update(note))
        }
        precondition(a.store.records.first { $0.id == note.id }?.text == "edited")
        b.store.toggleCompleted(task.id)
        try a.sync(catalog)
        try b.sync {
            precondition(b.store.moveToTopic(note.id, category: .idea, topicID: "two", catalog: received))
        }
        try b.sync()
        try a.sync(catalog)
        for peer in [a, b] {
            let merged = peer.store.records.first { $0.id == note.id }!
            precondition(merged.text == "edited" && catalog.topicID(for: merged) == "two")
            precondition(peer.store.records.first { $0.id == task.id }?.completed == true)
        }

        // A stale in-flight read cannot revive a local deletion. Only tombstones travel.
        try b.sync { precondition(b.store.delete(note.id)) }
        try b.sync()
        try a.sync(catalog)
        for peer in [a, b] {
            precondition(peer.document.deletions.map(\.id) == [note.id])
            precondition(peer.document.recentDeletions == nil && peer.store.recentlyDeleted.first?.id == note.id)
            precondition(peer.store.records.map(\.id) == [task.id])
        }
        try a.sync(catalog) { precondition(a.store.restoreDeleted(note.id)) }
        try a.sync(catalog)
        try b.sync()
        for peer in [a, b] {
            precondition(peer.document.deletions.isEmpty && peer.store.recentlyDeleted.isEmpty)
            precondition(peer.store.records.first { $0.id == note.id }?.text == "edited")
        }

        // Explicitly backdate both snapshots, so this checks actual rewrites even on coarse filesystems.
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for peer in [a, b] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: peer.snapshot.path) }
        try a.sync(catalog)
        try b.sync()
        for peer in [a, b] {
            let attributes = try FileManager.default.attributesOfItem(atPath: peer.snapshot.path)
            precondition(attributes[.modificationDate] as? Date == date)
        }

        // Simulate an external in-place rewrite. The lexically greater equal-date edit wins.
        let json = try String(contentsOf: a.snapshot, encoding: .utf8)
        let changed = json.replacingOccurrences(of: "\"edited\"", with: "\"rename\"")
        precondition(json != changed && json.utf8.count == changed.utf8.count)
        try Data(changed.utf8).write(to: a.snapshot)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: a.snapshot.path)
        try b.sync()
        precondition(b.store.records.first { $0.id == note.id }?.text == "rename")
    }

    static func purgeLifetime(_ root: URL) throws {
        let store = Device(root, "mobile").store
        let managed = store.localDirectory.appendingPathComponent("Attachments")
        let fm = FileManager.default
        try fm.createDirectory(at: managed, withIntermediateDirectories: true)
        let shared = managed.appendingPathComponent("sample.txt")
        let external = root.appendingPathComponent("original.txt")
        for file in [shared, external] { try Data("fixture".utf8).write(to: file) }
        let a = store.add("选花", kindOverride: .thought, attachment: .files([shared, external]), origin: .watchVoice)!
        let b = store.add("花展", kindOverride: .article, attachment: .files([shared]))!
        precondition(a.matchesSearch(["手表", "选花", "花园"], extraFields: ["花园"]))
        precondition(!b.matchesSearch(["手表"]))
        let original = store.folderSyncDocument!
        func deletion(_ id: UUID) -> CaptureDeletion {
            let entry = store.recentlyDeleted.first { $0.id == id }!
            precondition(entry.expiresAt.timeIntervalSince(entry.deletedAt) == 30 * 86_400)
            return .init(id: id, updatedAt: entry.deletedAt)
        }
        precondition(store.delete(a.id))
        let stale = deletion(a.id)
        precondition(store.restoreDeleted(a.id) && store.delete(a.id))
        precondition(!store.purgeDeleted([stale]))
        store.clearError()
        precondition(store.purgeDeleted([deletion(a.id)]))
        precondition(fm.fileExists(atPath: shared.path) && fm.fileExists(atPath: external.path))
        precondition(store.delete(b.id) && store.purgeDeleted([deletion(b.id)]))
        precondition(!fm.fileExists(atPath: shared.path) && fm.fileExists(atPath: external.path))
        let applied = try store.applyFolderSync(original)
        precondition(applied && store.records.isEmpty && store.recentlyDeleted.isEmpty)
        print("PASS source & topic search, 30-day retention, stale confirmation, shared assets and replay after purge")
    }

    static func attachments(_ root: URL) throws {
        let a = Device(root, "a"), b = Device(root, "b"), c = Device(root, "c")
        let file = root.appendingPathComponent("source.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ text: String, to target: URL) throws {
            try Data(text.utf8).write(to: target)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: target.path)
        }
        try write("before", to: file)
        var record = a.store.add("file", kindOverride: .article, attachment: .files([file]))!
        try a.sync()
        try b.sync()
        guard case .files(let first) = b.store.records.first?.attachment else { fatalError() }
        let original = try Data(contentsOf: first[0])
        precondition(first[0] != file && original == Data("before".utf8))

        // Same name, length and mtime. The file's content changed and must acquire a new hash.
        try write("second", to: file)
        record.text = "updated"
        precondition(a.store.update(record))
        try a.sync()
        try b.sync()
        guard case .files(let second) = b.store.records.first?.attachment else { fatalError() }
        let downloaded = try Data(contentsOf: second[0])
        precondition(first != second && downloaded == Data("second".utf8))

        let hash = second[0].deletingLastPathComponent().lastPathComponent
        let cloud = CaptureFolderExchange.snapshotDirectory(in: a.exchange.folder).appendingPathComponent("附件/" + hash)
        try write("broken", to: cloud)
        do { try c.sync(); fatalError("Corrupt remote asset accepted") } catch CaptureFolderError.badAsset {}
        precondition(c.store.records.isEmpty && !FileManager.default.fileExists(atPath: c.snapshot.path))
        try a.sync()
        try c.sync()
        precondition(c.store.records.first?.text == "updated")

        try FileManager.default.removeItem(at: file)
        do { try a.sync(); fatalError("Missing source accepted") } catch CaptureFolderError.unavailableAttachment {}
    }

    static func images(_ root: URL) throws {
        let a = Device(root, "a"), b = Device(root, "b")
        // A tiny PNG with opaque trailing data tests byte preservation without
        // introducing image compression or depending on a real photo library.
        var png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        png.append(Data(repeating: 7, count: 40_000))
        let invalid = Data(repeating: 8, count: 40_000)
        let image = a.store.add("照片", kindOverride: .article, attachment: .image(png))!
        let invalidID = a.store.add("未知", kindOverride: .article, attachment: .image(invalid))!.id
        let duplicate = b.store.add("同图", kindOverride: .article, attachment: .image(png))!
        try a.sync()
        try b.sync()
        try a.sync()
        let assets = CaptureFolderExchange.snapshotDirectory(in: a.exchange.folder).appendingPathComponent("附件")
        let names = try FileManager.default.contentsOfDirectory(atPath: assets.path)
        precondition(names.count == 1)
        for peer in [a, b] {
            let reopened = CaptureStore(fileURL: peer.store.localDirectory.appendingPathComponent("captures.json"))
            guard let migrated = reopened.records.first(where: { $0.id == image.id }),
                  case .files(let urls) = migrated.attachment else { fatalError("Missing image") }
            let bytes = try Data(contentsOf: urls[0])
            precondition(bytes == png && migrated.updatedAt == image.updatedAt && migrated.text == image.text)
            precondition(reopened.records.first { $0.id == duplicate.id }?.attachment == migrated.attachment)
            precondition(reopened.records.first { $0.id == invalidID }?.attachment == .image(invalid))
        }
        let blocked = Device(root, "blocked")
        let original = blocked.store.add("原图", kindOverride: .article, attachment: .image(png))!
        try Data().write(to: blocked.store.localDirectory.appendingPathComponent("Attachments"))
        let other = CaptureFolderExchange(folder: root.appendingPathComponent("other"),
                                          localDirectory: blocked.store.localDirectory, deviceID: UUID())
        let fallback = try other.exchange(blocked.document, localBrowseCatalog: nil)
        precondition(fallback.document.records == [original])
    }

    // iCloud can replace a previously read snapshot without going through the
    // receiver's NSFileCoordinator. Don't rely on foregrounding or a manual sync.
    static func liveWeekMoves(_ root: URL) async throws {
        let suite = "test.capture.week." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let phone = Device(root, "phone"), mac = Device(root, "mac")
        let task = phone.store.add("改期", kindOverride: .task, inferDueDate: false)!
        try phone.sync()
        let directory = phone.snapshot.deletingLastPathComponent()
        let cache = mac.exchange.cache
        precondition(!cache.hasUnreadPeer(in: directory, excluding: phone.exchange.deviceID))
        precondition(cache.hasUnreadPeer(in: directory, excluding: mac.exchange.deviceID))
        try mac.sync()
        precondition(!cache.hasUnreadPeer(in: directory, excluding: mac.exchange.deviceID))
        let receiver = CaptureFolderSync(store: mac.store, preferences: preferences)
        receiver.connect(to: mac.exchange.folder)
        await receiver.flushPendingChanges()
        let watching = Task { await receiver.runWhileOpen() }
        defer { watching.cancel(); receiver.stopWatching() }
        try await Task.sleep(for: .milliseconds(450))
        await receiver.flushPendingChanges()
        precondition(mac.store.records.first?.id == task.id)
        precondition(!receiver.transfer.pending && receiver.transfer.peerModified != nil)
        func deliver(_ expected: Date?) async throws {
            let data = try JSONEncoder().encode(CaptureSyncSnapshot(phone.document))
            try data.write(to: phone.snapshot, options: .atomic)
            precondition(cache.hasUnreadPeer(in: directory, excluding: mac.exchange.deviceID))
            for _ in 0..<40 {
                if let copy = mac.store.records.first, copy.id == task.id, copy.dueDate == expected,
                   copy.updatedAt == phone.store.records.first?.updatedAt { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            fatalError("Peer snapshot replaced but week plan did not refresh")
        }
        let date = Calendar.current.startOfDay(for: Date())
        let move = phone.store.moveWeekTask(task.id, revision: task.updatedAt, to: date)!
        try await deliver(date)
        precondition(phone.store.undoPostponement(move))
        try await deliver(nil)
        print("PASS live week reschedule and undo after uncoordinated snapshot replacements")
    }

    static func background(_ root: URL) async throws {
        let suite = "test.capture.sync." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let a = Device(root, "a"), b = Device(root, "b")
        try FileManager.default.createDirectory(at: a.exchange.folder, withIntermediateDirectories: true)
        let sync = CaptureFolderSync(store: a.store, preferences: prefs)
        sync.connect(to: a.exchange.folder)
        // Connect captured an empty snapshot. Exit before the debounce timer fires.
        let first = a.store.add("新增", kindOverride: .task)!
        a.store.toggleCompleted(first.id)
        sync.stopWatching()
        await sync.flushPendingChanges()
        guard case .finished = sync.state else { fatalError("Background exchange failed") }
        precondition(sync.hasPeerSnapshot == false, "本机写入不代表其他设备已连接")
        try b.sync()
        precondition(b.store.records.first?.completed == true)
        let memo = a.store.add("手表速记", kindOverride: .inbox, quickMemoText: "手表速记")!
        await sync.flushPendingChanges()
        try b.sync()
        precondition(b.store.records.first { $0.id == memo.id }?.quickMemoText == "手表速记")
        b.store.toggleCompleted(first.id)
        try b.sync()
        sync.syncNow()
        await sync.flushPendingChanges()
        precondition(a.store.records.first { $0.id == first.id }?.completed == false)
        precondition(sync.hasPeerSnapshot == true)
        sync.disconnect()
        precondition(sync.hasPeerSnapshot == nil && sync.transfer == CaptureTransfer())
    }
}
