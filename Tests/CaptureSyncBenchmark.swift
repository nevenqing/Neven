import Foundation
import ImageIO
import UniformTypeIdentifiers

// Use release optimization on both sides. 12 synthetic images, no user data.
@main @MainActor struct CaptureSyncBenchmark {
    static func measure<T>(_ label: String, runs: Int = 7, _ body: () throws -> T) rethrows -> T {
        var times = [Double]()
        var out: T!
        for _ in 0..<runs {
            let begin = DispatchTime.now().uptimeNanoseconds
            out = try autoreleasepool { try body() }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6)
        }
        print(
            label, String(format: "%.2f ms", times.sorted()[runs / 2]),
            times.map { String(format: "%.1f", $0) }.joined(separator: ","))
        return out
    }
    static func photo(_ n: Int) -> Data {
        let d = NSMutableData()
        let dest = CGImageDestinationCreateWithData(d as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        let w = 830
        var bytes = Data(repeating: 0, count: w * w * 4)
        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var seed = UInt64(n + 1)
            for i in 0..<w * w {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                raw.storeBytes(
                    of: UInt32(truncatingIfNeeded: seed >> 32) | 0xff00_0000, toByteOffset: 4 * i, as: UInt32.self)
            }
        }
        let cg = CGImage(
            width: w, height: w, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)!
        CGImageDestinationAddImage(dest, cg, nil)
        precondition(CGImageDestinationFinalize(dest))
        return d as Data
    }
    static func main() async throws {
        browsing()
        if CommandLine.arguments.contains("--large-library") { return }
        try exchange()
        try await notifications()
    }
    static func browsing() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12))!
        let tasks = (0..<10_000).map { index in
            let date = now.addingTimeInterval(-Double(index) * 3600)
            let due = now.addingTimeInterval(Double(index % 31 - 14) * 86400)
            return Capture(id: UUID(), text: "条目 \(index)", kind: .task, createdAt: date,
                           dueDate: due, completed: false, updatedAt: date,
                           taskMarkdown: "核对第 \(index) 份产品讨论记录、时间和后续工作。")
        }
        let notes = tasks.map { item in
            var copy = item
            copy.kind = .thought
            copy.dueDate = nil
            return copy
        }
        func count(_ records: [Capture], _ filters: [InboxSmartFilter]) -> Int {
            let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
            var count = 0
            for record in records {
                for filter in filters where filter.matches(record, hasTopic: false, dates: dates) { count += 1 }
            }
            return count
        }
        let taskCount = measure("task date counts") {
            count(tasks, [.taskToday, .taskOverdue, .taskTomorrow, .taskNextSeven])
        }
        let noteCount = measure("note date counts") {
            count(notes, [.ideaToday, .ideaYesterday, .memoWeek, .memoMonth])
        }
        let groups = measure("note grouping") {
            QuickMemoPeriod.groups(notes, now: now, calendar: calendar, separatesToday: true, separatesYesterday: true)
        }
        precondition(groups.flatMap(\.records).map(\.id) == notes.map(\.id))
        print("\(tasks.count) rows per category; totals", taskCount, noteCount, groups.count)

        let topics = (0..<20).map { InboxClassificationItem(id: "topic-\($0)", name: "分类 \($0)") }
        let assignments = Dictionary(uniqueKeysWithValues: tasks.enumerated().map { index, item in
            (item.id.uuidString, topics[index % topics.count].id)
        })
        let key = CaptureCategory.task.rawValue
        let catalog = CaptureBrowseCatalog(sections: [key: [.ungrouped(in: .task, items: topics)]],
                                           memberships: [key: assignments])
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        var position = 0
        measure("10k change topic + time filter + sort", runs: topics.count) {
            let selection = topics[position].id
            position += 1
            let result = tasks.filter {
                InboxSmartFilter.taskNextSeven.matches($0, hasTopic: true, dates: dates) &&
                    catalog.topicID(for: $0) == selection
            }.sorted { ($0.dueDate ?? now) < ($1.dueDate ?? now) }
            precondition(!result.isEmpty && result.count < tasks.count / topics.count)
        }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = CaptureStore(fileURL: file)
        precondition(store.importRecords(tasks) == tasks.count)
        let reopened = CaptureStore(fileURL: file)
        measure("10k first edit after reopen", runs: 1) { reopened.toggleCompleted(tasks.last!.id) }
        measure("10k toggle and atomic write", runs: 11) {
            reopened.toggleCompleted(tasks[7013].id)
            precondition(reopened.errorMessage == nil)
        }
        measure("10k save Markdown and atomic write", runs: 11) {
            precondition(reopened.setTaskMarkdown("编辑 \(UUID())", for: tasks[420].id))
        }
        let verification = CaptureStore(fileURL: file)
        precondition(verification.records.count == tasks.count && verification.records == reopened.records)
    }

    static func exchange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let deviceA = root.appendingPathComponent("A")
        let deviceB = root.appendingPathComponent("B")
        let folder = root.appendingPathComponent("sync")
        for dir in [deviceA, deviceB, folder] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        // Include the atomic write. Start with an empty store each time so
        // growing JSON does not obscure the cost of parsing a long capture.
        let longText = String(repeating: "今天讨论产品设计，明天跟进每一项调整。\n", count: 1000)
            + "https://example.org/notes"
        measure("explicit long note") {
            let newFile = root.appendingPathComponent(UUID().uuidString)
            let note = CaptureStore(fileURL: newFile).add(longText, kindOverride: .thought)!
            precondition(note.text == longText && note.dueDate == nil && note.link?.host == "example.org")
        }
        let file = deviceA.appendingPathComponent("captures.json")
        let now = Date()
        var doc = CaptureDocument()
        for i in 0..<1372 {
            let t = now.addingTimeInterval(-Double(i) * 60)
            var r = Capture(
                id: UUID(), text: "整理第\(i)份产品设计会议记录及跟进计划", kind: i < 1002 ? .task : .thought, createdAt: t,
                dueDate: i < 920 ? t : nil, completed: i < 920, updatedAt: t, dueDateIsManual: true)
            if i < 1002 { r.taskMarkdown = String(repeating: "确认试用范围，核对内容。\n", count: 5) }
            if i == 1040 { r.quickMemoText = "速记" }
            if i >= 1360 { r.attachment = .image(photo(i)) }
            doc.records.append(r)
        }
        doc.deletions = (0..<3177).map { _ in CaptureDeletion(id: UUID(), updatedAt: now) }
        let original = try JSONEncoder().encode(doc)
        try original.write(to: file)
        print("original bytes", original.count)
        let store = measure("load legacy", runs: 3) { CaptureStore(fileURL: file) }
        let receipts = doc.records.suffix(96).map(\.id) + doc.deletions.suffix(96).map(\.id)
            + (0..<64).map { _ in UUID() }
        measure("check 256 receipts") {
            precondition(receipts.filter { store.hasProcessed($0) }.count == 192)
        }
        let id = doc.records[980].id
        measure("first commit", runs: 1) { store.toggleCompleted(id) }
        precondition(store.errorMessage == nil && store.records[980].completed)
        measure("toggle commit") { store.toggleCompleted(id) }
        measure("memo save") {
            var m = doc.records[1040]
            m.quickMemoText = UUID().uuidString
            m.updatedAt = Date()
            precondition(store.saveQuickMemo(m))
        }
        print("saved bytes", (try Data(contentsOf: file)).count)
        _ = measure("reopen") { CaptureStore(fileURL: file) }
        let hits = measure("search") { store.records.filter { $0.matchesSearch(["会议", "未命中"]) }.count }
        precondition(hits == 0)
        let exA = CaptureFolderExchange(folder: folder, localDirectory: deviceA, deviceID: UUID())
        let exB = CaptureFolderExchange(folder: folder, localDirectory: deviceB, deviceID: UUID())
        let b = CaptureStore(fileURL: deviceB.appendingPathComponent("captures.json"))
        func sync(_ ex: CaptureFolderExchange, _ s: CaptureStore) throws {
            let base = s.folderSyncDocument!
            let r = try ex.exchange(base, localBrowseCatalog: nil)
            let applied = try s.applyFolderSync(r.document, since: base)
            precondition(applied)
        }
        try measure("first A to B", runs: 1) {
            try sync(exA, store)
            try sync(exB, b)
        }
        print("synced bytes", (try Data(contentsOf: file)).count)
        measure("synced toggle") { store.toggleCompleted(id) }
        measure("synced memo") {
            var m = doc.records[1040]
            m.quickMemoText = UUID().uuidString
            m.updatedAt = Date()
            precondition(store.saveQuickMemo(m))
        }
        _ = measure("synced reopen") { CaptureStore(fileURL: file) }
        try sync(exA, store)
        try sync(exB, b)
        try measure("steady exchange", runs: 5) { try sync(exA, store) }
        try measure("edit A to B", runs: 5) {
            store.toggleCompleted(id)
            try sync(exA, store)
            try sync(exB, b)
            precondition(store.records[980].completed == b.records[980].completed)
        }
        let docs = try FileManager.default.contentsOfDirectory(
            at: CaptureFolderExchange.snapshotDirectory(in: folder), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }
        print("snapshots", try docs.map { try Data(contentsOf: $0).count })
        for r in b.records.suffix(12) {
            let orig = doc.records.first(where: { $0.id == r.id })!
            guard case .image(let data) = orig.attachment else { fatalError() }
            switch r.attachment {
            case .image(let raw): precondition(raw == data)
            case .files(let urls):
                let raw = try Data(contentsOf: urls[0])
                precondition(raw == data)
            default: fatalError()
            }
        }
        print("PASS")
    }
    static func notifications() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sa = "test." + UUID().uuidString
        let sb = "test." + UUID().uuidString
        let pa = UserDefaults(suiteName: sa)!
        let pb = UserDefaults(suiteName: sb)!
        defer {
            pa.removePersistentDomain(forName: sa)
            pb.removePersistentDomain(forName: sb)
            try? FileManager.default.removeItem(at: root)
        }
        let a = CaptureStore(fileURL: root.appendingPathComponent("A/captures.json"))
        let b = CaptureStore(fileURL: root.appendingPathComponent("B/captures.json"))
        let x = CaptureFolderSync(store: a, preferences: pa)
        let y = CaptureFolderSync(store: b, preferences: pb)
        let item = a.add("测试", kindOverride: .task)!
        x.connect(to: folder)
        await x.flushPendingChanges()
        y.connect(to: folder)
        await y.flushPendingChanges()
        let xt = Task { await x.runWhileOpen() }
        let yt = Task { await y.runWhileOpen() }
        defer {
            xt.cancel()
            yt.cancel()
            x.stopWatching()
            y.stopWatching()
        }
        try await Task.sleep(for: .seconds(1))
        for i in 0..<6 {
            let send = i % 2 == 0 ? a : b
            let receive = i % 2 == 0 ? b : a
            let start = Date()
            send.toggleCompleted(item.id)
            while receive.records.first?.completed != send.records.first?.completed {
                try await Task.sleep(for: .milliseconds(5))
                if Date().timeIntervalSince(start) > 5 { fatalError("Missed file notification") }
            }
            print(
                i % 2 == 0 ? "A→B" : "B→A", Int(Date().timeIntervalSince(start) * 1000), "ms",
                receive.records.first?.completed == send.records.first?.completed)
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
