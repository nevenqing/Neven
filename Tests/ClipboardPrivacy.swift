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
        try verifyCredentialFiltering(directory: directory, board: board)
        try verifyWeChatImages(directory: directory.resolvingSymlinksInPath(), board: board)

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
        let clip = store.entries[0]
        precondition(store.renameEntry(clip.id, to: "  新名称  "))
        precondition(store.register(clip))
        precondition(store.entries.first?.displayAlias == "新名称" && store.entries.first?.text == "After resume")
        precondition(store.renameEntry(clip.id, to: " "))
        precondition(store.entries.first?.displayAlias == nil)
        let group = store.createCollection("Fixture")!
        store.setCollectionColor(group.id, to: .blue)
        precondition(store.collections.first?.labelColor == .blue)
        store.setCollectionColor(group.id, to: .neutral)
        precondition(makeStore(true).collections.first?.labelColor == .neutral)
        store.setCollectionColor(group.id, to: .pink)
        precondition(store.collections.first?.labelColor == .pink)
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

    static func verifyWeChatImages(directory: URL, board: NSPasteboard) throws {
        let root = directory.appendingPathComponent("xwechat_files")
        let folder = root.appendingPathComponent("test/temp/RWTemp/2026-12")
        let history = directory.appendingPathComponent("wechat.json")
        let file = folder.appendingPathComponent("export.png")
        let ordinary = directory.appendingPathComponent("ordinary.png")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        try png.write(to: file)
        try png.write(to: ordinary)
        func make() -> ClipboardStore {
            ClipboardStore(storageURL: history, pasteboard: board, weChatFiles: root,
                           recordByDefault: true, sourceApplication: { nil })
        }
        let store = make()
        store.checkForChanges()
        func copyFiles(_ files: [URL]) {
            board.clearContents()
            precondition(board.writeObjects(files.map { $0 as NSURL }))
            store.checkForChanges()
        }
        copyFiles([ordinary])
        precondition(store.entries.first?.kind == .file)
        copyFiles([file, ordinary])
        precondition(store.entries.first?.fileURLs == [file, ordinary])
        let legacy = ClipboardEntry(kind: .file, text: nil, imageData: nil, fileURLs: [file],
                                    createdAt: Date(), sourceName: "微信")
        precondition(store.restore(legacy))
        precondition(board.data(forType: .png) == png && board.string(forType: .fileURL) == nil)
        copyFiles([file])
        precondition(store.entries.first?.kind == .image)
        try fm.removeItem(at: file)
        let restored = make()
        precondition(restored.restore(restored.entries[0]) && board.data(forType: .png) == png)
        precondition(NSImage(pasteboard: board) != nil)
        let revision = board.changeCount
        precondition(!restored.restore(legacy) && board.changeCount == revision && restored.errorMessage != nil)
        try fm.createSymbolicLink(at: file, withDestinationURL: ordinary)
        precondition(!restored.restore(legacy) && board.changeCount == revision)
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        item.setData(png, forType: .png)
        board.clearContents()
        precondition(board.writeObjects([item]))
        store.checkForChanges()
        precondition(store.entries.first?.kind == .image && store.entries.count == 3)
        let live = store.entries[0]
        precondition(store.preparePaste(live) != nil)
        precondition(board.string(forType: .fileURL) == nil && board.data(forType: .png) == png)
        // Simulate a URL whose contents the reader cannot access.
        try fm.removeItem(at: file)
        copyFiles([file])
        let denied = store.entries[0]
        precondition(denied.kind == .file)
        let exportRevision = board.changeCount
        precondition(store.preparePaste(denied) == nil && board.changeCount == exportRevision)
        precondition(make().preparePaste(denied) == nil)
        board.clearContents()
        board.setString("Keep me", forType: .string)
        precondition(store.preparePaste(denied) == nil && board.string(forType: .string) == "Keep me")
        try png.write(to: file)
        precondition(!store.copyAuthorizedImage(ordinary, for: denied.id))
        precondition(store.copyAuthorizedImage(file, for: denied.id) && board.data(forType: .png) == png)
        try fm.removeItem(at: file)
        let repaired = make()
        precondition(repaired.entries[0].id == denied.id && repaired.imageData(for: repaired.entries[0]) == png)
        // WeChat also exports file://localhost/.../RWTemp/yyyy-MM/<id>/<id>.jpg.
        let nested = folder.appendingPathComponent(String(repeating: "a", count: 32))
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let jpegFile = nested.appendingPathComponent("photo.jpg")
        let link = NSPasteboardItem()
        link.setString("file://localhost" + jpegFile.path, forType: .fileURL)
        board.clearContents()
        precondition(board.writeObjects([link]))
        store.checkForChanges()
        let nestedRow = store.entries[0]
        let temp = folder.deletingLastPathComponent()
        precondition(nestedRow.kind == .file && store.weChatFolder(for: nestedRow.id)?.path == temp.path)
        let count = board.changeCount
        precondition(store.preparePaste(nestedRow) == nil && board.changeCount == count)
        precondition(!store.authorizeWeChatFolder(root, for: nestedRow.id))
        precondition(!store.authorizeWeChatFolder(nested, for: nestedRow.id))
        precondition(store.authorizeWeChatFolder(temp, for: nestedRow.id))
        let reopened = make()
        precondition(reopened.hasWeChatFolder)
        let jpeg = bitmap.representation(using: .jpeg, properties: [:])!
        try jpeg.write(to: jpegFile)
        precondition(reopened.preparePaste(nestedRow) != nil)
        precondition(board.data(forType: .init("public.jpeg")) == jpeg)
        precondition(board.data(forType: .png) != nil && board.string(forType: .fileURL) == nil)
        try fm.removeItem(at: jpegFile)
        let cached = make()
        precondition(cached.entries.first?.id == nestedRow.id && cached.imageData(for: cached.entries[0]) == jpeg)
        cached.forgetWeChatFolder()
        precondition(!make().hasWeChatFolder)
        print("PASS WeChat flat/nested exports, blocked access, folder selection, restart, cached paste and revocation")
    }

    static func verifyCredentialFiltering(directory: URL, board: NSPasteboard) throws {
        let file = directory.appendingPathComponent("filtered.json")
        let store = ClipboardStore(storageURL: file, pasteboard: board, recordByDefault: true, sourceApplication: { nil })
        store.checkForChanges()
        func copy(_ text: String, link: String? = nil, html: String? = nil, rtf: String? = nil) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if let link { item.setString(link, forType: .URL) }
            if let html { item.setData(Data(html.utf8), forType: .html) }
            if let rtf { item.setData(Data(rtf.utf8), forType: .rtf) }
            precondition(board.writeObjects([item]))
            store.checkForChanges()
        }
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let key = "sk-" + value
        copy("记录 API Key 的设置方式", html: "<b>设置</b>")
        copy("https://example.org/task-" + value)
        precondition(store.entries.count == 2 && store.entries.last?.htmlData != nil)
        let before = try Data(contentsOf: file)
        copy(key)
        copy("密钥为 sk-proj-" + value + "。")
        copy("Authorization: Bearer " + value)
        copy("X-Api-Key: " + value)
        copy("文档", link: "https://example.org/search?q=sk%2D" + value)
        copy("示例", html: "<b>sk-</b>" + value)
        copy("示例", html: "<a href='https://example.org/?key=" + key + "'>打开</a>")
        copy("示例", rtf: "{\\rtf1\\ansi sk-{\\b " + value + "}}")
        let after = try Data(contentsOf: file)
        precondition(before == after && store.entries.count == 2)
        copy("普通剪贴板文本")
        precondition(store.entries.count == 3 && store.entries.first?.text == "普通剪贴板文本")
        print("PASS credentials skipped in new text, links, HTML and RTF without changing history")
    }
}
