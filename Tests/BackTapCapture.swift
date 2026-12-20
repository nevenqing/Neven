import Foundation

@main @MainActor
struct BackTapCapture {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        checkGestures()
        try checkRoutes()
        checkClipboard(in: root)
        try checkScreenshot(in: root.appendingPathComponent("a"), deleting: .collection)
        try checkScreenshot(in: root.appendingPathComponent("b"), deleting: .task)
        print("Back Tap passed: source selection, deduplication, both destinations, shared attachments and sync")
    }

    static func checkGestures() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for swapped in [false, true, false] {
            if swapped || defaults.object(forKey: BackTapGesture.swapKey) != nil {
                defaults.set(swapped, forKey: BackTapGesture.swapKey)
            }
            let value = defaults.bool(forKey: BackTapGesture.swapKey)
            precondition(BackTapGesture.double.destination(swapped: value) == (swapped ? .task : .collection))
            precondition(BackTapGesture.triple.destination(swapped: value) == (swapped ? .collection : .task))
        }
        let trial = BackTapTrial.shared
        precondition(!trial.observe(.double))
        trial.begin()
        precondition(trial.observe(nil) && trial.legacy && trial.received.isEmpty)
        precondition(trial.observe(.triple) && !trial.legacy && trial.last == .triple)
        precondition(trial.observe(.triple) && trial.received.count == 1)
        precondition(trial.observe(.double) && trial.received.count == 2)
        trial.begin()
        precondition(trial.received.isEmpty && trial.last == nil)
        trial.end()
        precondition(!trial.observe(.double) && !trial.observe(nil))
    }

    static func checkRoutes() throws {
        let now = Date(), saved = UUID()
        let legacy = try JSONDecoder().decode(PhoneCaptureCheckpoint.self, from: Data(#"{"date":0,"clipboardCount":7}"#.utf8))
        precondition(legacy.source == nil && legacy.taskID == nil && legacy.collectionID == nil)
        var previous = PhoneCaptureCheckpoint(date: now, clipboardCount: 7, screenshotID: "a",
                                             source: .clipboard, collectionID: saved)
        func route(_ destination: PhoneCaptureDestination, seconds: Double = 1, count: Int = 7,
                   photo: String? = "a", fixed: PhoneCaptureDecision.Choice? = nil) -> PhoneCaptureDecision.Route {
            let time = now.addingTimeInterval(seconds)
            let choice = fixed ?? PhoneCaptureDecision.choose(
                now: time, screenshotID: photo, screenshotDate: time, clipboardCount: count,
                hasClipboard: true, previous: previous, lastObservation: nil)
            return PhoneCaptureDecision.route(choice, to: destination, now: time, screenshotID: photo,
                                               clipboardCount: count, hasClipboard: true, previous: previous)
        }
        precondition(route(.collection) == .alreadySaved)
        precondition(route(.task) == .reuse(saved))
        precondition(route(.task, seconds: 31) == .noChange)
        precondition(route(.task, count: 8) == .read(.clipboard))
        precondition(route(.task, photo: "new") == .read(.screenshot))
        precondition(route(.task, photo: nil, fixed: .clipboard) == .reuse(saved))
        previous.remember(UUID(), for: .task)
        previous = try JSONDecoder().decode(PhoneCaptureCheckpoint.self, from: JSONEncoder().encode(previous))
        precondition(route(.task) == .alreadySaved && route(.collection) == .alreadySaved)
        previous = PhoneCaptureCheckpoint(date: now, clipboardCount: 7, screenshotID: "a",
                                          source: .screenshot, taskID: saved)
        precondition(route(.collection) == .reuse(saved))
        precondition(route(.task) == .alreadySaved)
        precondition(route(.task, fixed: .clipboard) == .read(.clipboard))
        precondition(route(.collection, photo: nil) == .noChange)
        precondition(route(.collection, count: 8) == .read(.clipboard))
        precondition(PhoneCaptureDecision.choose(now: now, screenshotID: "b", screenshotDate: now.addingTimeInterval(-2),
            clipboardCount: 9, hasClipboard: true, previous: nil,
            lastObservation: (now.addingTimeInterval(-1), 8)) == .clipboard)
    }

    static func checkClipboard(in root: URL) {
        let store = CaptureStore(fileURL: root.appendingPathComponent("clipboard.json"))
        let link = URL(string: "https://example.org/2030-11-20")!
        let web = PhoneCaptureMaterial(text: link.absoluteString, origin: .phoneClipboard)
        let bookmark = web.save(to: .collection, in: store)!
        let task = PhoneCaptureMaterial.reusing(bookmark)!.save(to: .task, in: store)!
        precondition(bookmark.category == .collection && bookmark.link == link && bookmark.topicAssignment == nil)
        precondition(task.category == .task && task.link == link && task.topicAssignment == nil && task.dueDate == nil)
        precondition(task.taskMarkdown == link.absoluteString && task.text == "稍后阅读 · example.org")
        precondition(PhoneCaptureMaterial.reusing(task)?.text == link.absoluteString)
        let text = PhoneCaptureMaterial(text: "明天上午九点开会\n- 确认日程\n- 准备材料", origin: .phoneClipboard)
        let reference = text.save(to: .collection, in: store)!
        let action = PhoneCaptureMaterial.reusing(reference)!.save(to: .task, in: store)!
        precondition(reference.category == .collection && reference.dueDate == nil)
        precondition(action.category == .task && action.dueDate != nil && action.taskMarkdown == reference.noteMarkdown)
        let table = "|姓名|进度|\n|---|---|\n|张三|完成|"
        let record = PhoneCaptureMaterial(text: table, origin: .phoneClipboard).save(to: .task, in: store)!
        let copy = PhoneCaptureMaterial.reusing(record)!.save(to: .collection, in: store)!
        precondition(copy.noteMarkdown == table && record.taskMarkdown == table)
    }

    static func checkScreenshot(in root: URL, deleting category: CaptureCategory) throws {
        let local = root.appendingPathComponent("phone"), file = local.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        let bytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let material = try PhoneCaptureMaterial.image(bytes, title: "截图 · 2026-12-17 21:12",
                                                      origin: .phoneScreenshot, in: local)
        let bookmark = material.save(to: .collection, in: store)!
        let task = PhoneCaptureMaterial.reusing(bookmark)!.save(to: .task, in: store)!
        precondition(task.category == .task && task.dueDate == nil && task.origin == .phoneScreenshot)
        precondition(bookmark.category == .collection && bookmark.id != task.id && bookmark.attachment == task.attachment)

        let share = root.appendingPathComponent("folder")
        let phone = CaptureFolderExchange(folder: share, localDirectory: local, deviceID: UUID())
        let mac = CaptureFolderExchange(folder: share, localDirectory: root.appendingPathComponent("mac"), deviceID: UUID())
        _ = try phone.exchange(store.folderSyncDocument!, localBrowseCatalog: nil)
        let pair = try mac.exchange(CaptureDocument(), localBrowseCatalog: nil).document
        precondition(pair.records.count == 2 && pair.records[0].attachment == pair.records[1].attachment)
        let deleted = category == .collection ? bookmark.id : task.id
        precondition(store.delete(deleted))
        let tombstones = Set(store.folderSyncDocument!.deletions.map(\.identity))
        precondition(store.purgeDeleted(tombstones))
        let reloaded = CaptureStore(fileURL: file).folderSyncDocument!
        _ = try phone.exchange(reloaded, localBrowseCatalog: nil)
        let received = try mac.exchange(pair, localBrowseCatalog: nil).document
        for document in [reloaded, received] {
            precondition(document.records.count == 1 && document.records[0].category != category)
            guard case .files(let files) = document.records[0].attachment else { fatalError("Missing attachment") }
            let data = try Data(contentsOf: files[0])
            precondition(data == bytes)
        }
    }
}
