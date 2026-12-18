import AppKit

// Standalone test with ClipboardStore.swift and WorkspaceConfiguration.swift.
// No system clipboard, application support archive, or real previews.
enum SuishouBrand { static let name = "Neven" }
enum ClipboardPreview {
    static func imageThumbnail(_ data: Data, maxPixels: Int) async -> NSImage? {
        preconditionFailure("Unexpected thumbnail request")
    }
}

@main @MainActor
enum ClipboardPrivacy {
    static func main() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var reads = 0
        func makeStore(_ enabled: Bool) -> ClipboardStore {
            ClipboardStore(storageURL: url, pasteboard: board, recordByDefault: enabled) {
                reads += 1
                return nil
            }
        }
        func copy(_ text: String) {
            board.clearContents()
            precondition(board.setString(text, forType: .string))
        }

        let installed = ClipboardStore(storageURL: url, pasteboard: board, sourceApplication: { nil })
        #if NEVEN_STANDALONE
        precondition(!installed.isRecording)
        #else
        precondition(installed.isRecording)
        #endif
        precondition(makeStore(true).isRecording)
        let store = makeStore(false)
        store.start()
        copy("Before opt-in")
        store.checkForChanges()
        precondition(!store.isRecording && reads == 0 && !fm.fileExists(atPath: url.path))
        store.setRecording(true)
        store.checkForChanges()
        precondition(reads == 0 && store.entries.isEmpty && makeStore(false).isRecording)
        copy("After opt-in")
        store.checkForChanges()
        precondition(reads == 1 && store.entries.first?.text == "After opt-in")
        store.setRecording(false)
        copy("While paused")
        store.checkForChanges()
        precondition(reads == 1 && !makeStore(true).isRecording)
        store.setRecording(true)
        store.checkForChanges()
        precondition(reads == 1 && store.entries.count == 1)
        copy("After resume")
        for _ in 0..<60 where store.entries.count == 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(reads == 2 && store.entries.first?.text == "After resume")
        let group = store.createCollection("Fixture")!
        store.toggleCollection(group.id, for: store.entries[0].id)
        let original = directory.appendingPathComponent("original.txt")
        try Data("fixture".utf8).write(to: original)
        precondition(store.register(.init(kind: .file, text: nil, imageData: nil, fileURLs: [original],
                                           createdAt: .now, sourceName: nil)))
        let image = ClipboardEntry(kind: .image, text: nil, imageData: Data([1, 2, 3]), fileURLs: [],
                                   createdAt: .now, sourceName: nil)
        precondition(store.register(image))
        let cached = url.appendingPathExtension("images").appendingPathComponent(image.id.uuidString)
        store.clearHistory()
        precondition(store.entries.count == 1 && store.undoEntryCount == 3 && fm.fileExists(atPath: cached.path))
        store.setRecording(false)
        await store.eraseLocalHistory()
        let restored = makeStore(true)
        precondition(!restored.isRecording && !restored.hasUngroupedHistory && !restored.undoLastDeletion())
        precondition(restored.entries.count == 1 && restored.entries[0].collectionIDs == [group.id])
        precondition(restored.collections.first?.id == group.id)
        precondition(fm.fileExists(atPath: original.path) && !fm.fileExists(atPath: cached.path))

        let unreadable = Data("invalid".utf8)
        try unreadable.write(to: url)
        let broken = makeStore(true)
        broken.start()
        broken.setRecording(true)
        copy("Never recorded")
        broken.checkForChanges()
        let retained = try Data(contentsOf: url)
        precondition(!broken.isRecording && reads == 2 && retained == unreadable)
        try fm.removeItem(at: url)
        let unwritable = makeStore(true)
        unwritable.start()
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        unwritable.setRecording(false)
        copy("After failed write")
        unwritable.checkForChanges()
        precondition(!unwritable.isRecording && unwritable.errorMessage != nil && reads == 2)
        print("PASS clipboard default \(installed.isRecording), opt-in, pause, resume, erase, corrupt archive and write failure")
    }
}
