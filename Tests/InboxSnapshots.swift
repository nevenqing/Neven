import SwiftUI
import WebKit

@main @MainActor
enum InboxSnapshots {
    static let temp = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("fixture")
    static func main() {
        // Do not carry view choices between independent fixture runs.
        resetLayout()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                try await snapshot()
                print("PASS isolated inbox appearance snapshots")
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
        app.run()
    }

    private static func resetLayout() {
        for key in ["inbox.workspace.categoriesVisible", "browse.tasks.view", "browse.tasks.period",
                    "browse.notes.cards", "browse.collection.gallery",
                    "browse.notes.categories", "browse.collection.categories"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func clipboardNote() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let root = temp.appendingPathComponent("clipboard-note")
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let clipboard = ClipboardStore(storageURL: root.appendingPathComponent("clipboard.json"),
                                       pasteboard: board, sourceApplication: { nil })
        let shelf = ClipboardShelfController(store: clipboard, inbox: store, attachmentDirectory: root)
        clipboard.checkForChanges()
        let text = "到 [报价单](https://example.org/plan) 确认。\n\n- [ ] 复核\n- [ ] 发出"
        board.clearContents()
        precondition(board.setString(text, forType: .string))
        clipboard.checkForChanges()
        let entry = clipboard.entries.first!
        for _ in 0..<2 {
            let saved = await shelf.addToInbox(entry.id, destination: .idea)
            precondition(saved && store.records.count == 1)
        }
        let note = store.records[0]
        precondition(note.category == .idea && note.unifiedNoteText == text && note.origin == .macClipboard)
        precondition(note.matchesSearch(["报价单", "发出"]) && board.string(forType: .string) == text)
        print("PASS clipboard to note preserves inline link, paragraph break, checklist and duplicate delivery")
    }

    static func intake(_ clipboard: ClipboardStore, board: NSPasteboard) throws {
        clipboard.checkForChanges()
        func copy(_ plain: String) {
            board.clearContents()
            precondition(board.setString(plain, forType: .string))
            clipboard.checkForChanges()
        }
        copy("测试剪贴板")
        copy("测试剪贴板")
        precondition(clipboard.entries.count == 1)
        let clip = clipboard.entries[0]
        let group = clipboard.createCollection("测试分组")!
        let drop = ClipboardInboxDrop()
        let revision = board.changeCount
        func add(_ id: UUID) -> Bool { clipboard.addToCollection(group.id, for: id) }
        drop.begin(clip.id)
        drop.end()
        precondition(!drop.commitCollection(add) && clipboard.entries[0].collectionIDs.isEmpty)
        for _ in 0..<2 {
            drop.begin(clip.id)
            precondition(drop.commitCollection(add) && !drop.commitCollection(add))
            drop.end()
        }
        precondition(clipboard.entries[0].collectionIDs == [group.id])
        let other = clipboard.createCollection("另一组")!
        precondition(clipboard.addToCollection(other.id, for: clip.id))
        precondition(clipboard.entries[0].collectionIDs == [group.id, other.id])
        clipboard.toggleCollection(other.id, for: clip.id)
        precondition(clipboard.entries[0].collectionIDs == [group.id])
        precondition(!clipboard.addToCollection(other.id, for: UUID()) && board.changeCount == revision)
        precondition(!clipboard.renameCollection(group.id, to: "  "))
        precondition(!clipboard.renameCollection(group.id, to: other.name))
        precondition(clipboard.renameCollection(group.id, to: "  营业执照  "))
        clipboard.setCollectionColor(group.id, to: .purple)
        clipboard.deleteCollection(other.id)
        precondition(!clipboard.addToCollection(other.id, for: clip.id))
        print("PASS clipboard group drop, cancellation, repeat, multiple groups and stale destinations")
        let restored = ClipboardStore(storageURL: temp.appendingPathComponent("clipboard.json"), pasteboard: board,
                                      sourceApplication: { nil })
        precondition(restored.collections.first?.name == "营业执照" && restored.collections.first?.labelColor == .purple)
        precondition(restored.entries.first?.collectionIDs.contains(group.id) == true)
        let reserved = clipboard.reserveInboxCapture(for: clip.id, replacing: false)!
        precondition(clipboard.markInInbox(clip.id))
        precondition(clipboard.reserveInboxCapture(for: clip.id, replacing: false) == reserved)
        clipboard.toggleRecording()
        copy("暂停时不应采集")
        clipboard.toggleRecording()
        precondition(clipboard.entries.count == 1 && clipboard.restore(clip))
        precondition(board.string(forType: .string) == clip.text)
        clipboard.delete(clip.id)
        precondition(clipboard.entries.isEmpty && clipboard.undoLastDeletion())
        precondition(clipboard.entries[0].isInInbox && clipboard.entries[0].collectionIDs.contains(group.id))
        clipboard.deleteCollection(group.id)
        precondition(clipboard.entries[0].collectionIDs.isEmpty)
        let anchor = ClipboardDropButton(category: nil)
        drop.anchor = anchor
        var destinations: [CaptureCategory?] = []
        anchor.save = { id, target in
            precondition(id == clip.id)
            destinations.append(target)
        }
        for category: CaptureCategory? in [nil, .task, .idea, .collection] {
            drop.begin(clip.id)
            precondition(drop.commit(category) && !drop.commit(category))
            drop.end()
        }
        precondition(destinations == [nil, .task, .idea, .collection])
        print("PASS intelligent drop and explicit task, note and bookmark drop delivered once")
        print("PASS private clipboard capture, deduplication, pause, restore, filing, send receipt and undo")
        let folder = temp.appendingPathComponent("flomo")
        let files = folder.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("sample".utf8).write(to: files.appendingPathComponent("plan.txt"))
        let input = folder.appendingPathComponent("notes.json")
        let id = UUID()
        let item: [String: Any] = ["id": id.uuidString, "text": "旅行记录", "createdAt": "2026-01-01T10:00:00Z",
                                   "attachments": ["files/plan.txt", "files/missing.jpg"]]
        func write(_ rows: [[String: Any]]) throws {
            try JSONSerialization.data(withJSONObject: ["version": 1, "source": "flomo", "notes": rows]).write(to: input)
        }
        try write([item])
        let batch = try FlomoImport.readExport(at: input)
        precondition(batch.notes.count == 1 && batch.notes.first?.id == id)
        precondition(batch.notes.first?.files.count == 1 && batch.notes.first?.missingFiles == ["files/missing.jpg"])
        try write([item, item])
        precondition((try? FlomoImport.readExport(at: input)) == nil)
        print("PASS flomo manifest, missing files and duplicate identity checks")
    }

    static var state = ""
    static var dockModule: NevenModule?
    // Drive the actual sidebar, bypassing neither the inspector nor its save barrier.
    static func rapidTaskSwitch(_ window: NSWindow, store: CaptureStore, session: InboxDetailSession) async throws {
        let original = store.records.first { $0.kind == .task && $0.taskMarkdown?.contains("核对布局") == true }!
        let tomorrow = store.records.first { row in
            row.kind == .task && row.dueDate.map(Calendar.current.isDateInTomorrow) == true
        }!
        let snapshot = Dictionary(uniqueKeysWithValues: store.records.map { ($0.id, $0.taskMarkdown ?? "") })
        let edit = "切换前最后输入的一行\n\n| 项目 | 状态 |\n| --- | --- |\n| 测试 | 已完成 |"
        func web(_ view: NSView) -> WKWebView? {
            if let editor = view as? WKWebView { return editor }
            for child in view.subviews {
                if let editor = web(child) { return editor }
            }
            return nil
        }
        func waitForBody(_ text: String, leaving prior: WKWebView? = nil) async throws -> WKWebView {
            let limit = ContinuousClock.now + .seconds(6)
            while ContinuousClock.now < limit {
                if session.feedback.target == nil, let root = window.contentView, let current = web(root),
                   current !== prior, !current.isLoading,
                   let value = try? await current.evaluateJavaScript("currentMarkdown()") as? String,
                   value == text { return current }
                try await Task.sleep(for: .milliseconds(15))
            }
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        func click(_ y: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: .init(x: 152, y: 620 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(9))
            }
        }
        let first = try await waitForBody(original.taskMarkdown!)
        // Deliberately leave the final keystroke in WebKit without a Swift notification.
        _ = try await first.callAsyncJavaScript("toggleSource(); rawInput.value = text;",
                                                arguments: ["text": edit], contentWorld: .page)
        for y: CGFloat in [144, 182, 106, 144, 106, 182] { try await click(y) }
        let second = try await waitForBody(tomorrow.taskMarkdown ?? "", leaving: first)
        try await click(106)
        let returned = try await waitForBody(edit, leaving: second)
        try await Task.sleep(for: .milliseconds(500))
        let file = temp.appendingPathComponent("captures.json")
        let doc = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: file))
        var expected = snapshot
        expected[original.id] = edit
        precondition(Dictionary(uniqueKeysWithValues: doc.records.map { ($0.id, $0.taskMarkdown ?? "") }) == expected)
        _ = try await returned.callAsyncJavaScript("toggleSource(); rawInput.value = text;",
                                                   arguments: ["text": original.taskMarkdown!], contentWorld: .page)
        let saved = await withCheckedContinuation { result in
            session.flushRecord(original.id) { result.resume(returning: $0) }
        }
        precondition(saved && store.records.first(where: { $0.id == original.id })?.taskMarkdown == original.taskMarkdown)
        print("PASS AppKit rapid category switches, final task edit on disk and no cross-record changes")
    }

    // Send AppKit events directly to the isolated 1050 × 620 test window. Never
    // use the system event stream or a foreground application for this check.
    static func inspect(_ window: NSWindow) async throws {
        func click(_ x: CGFloat, _ y: CGFloat, expect: String, dock: NevenModule?) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 620 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(kind == .leftMouseDown ? 45 : 500))
            }
            // A cold WebKit editor flushes asynchronously before a module change.
            for _ in 0..<80 where state != expect { try await Task.sleep(for: .milliseconds(50)) }
            guard state == expect else {
                print("FAIL click expected \(expect), got \(state)")
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            precondition(dockModule == dock, "Dock did not follow \(expect)")
            if let host = window.contentView, ["board", "calendar", "search"].contains(state) {
                try writeSnapshot(host, name: "task-" + state)
            }
            print("PASS AppKit click " + state)
        }
        precondition(dockModule == .task)
        try await click(36, 145, expect: "idea", dock: .note)
        try await click(36, 190, expect: "collection", dock: .bookmark)
        try await click(36, 235, expect: "journal", dock: .diary)
        try await click(36, 100, expect: "task", dock: .task)
        try await click(590, 34, expect: "board", dock: .task)
        try await click(930, 34, expect: "calendar", dock: .task)
        try await click(36, 288, expect: "search", dock: nil)
        print("PASS Dock follows sidebar and global search")
    }

    static func writeSnapshot(_ host: NSView, name: String) throws {
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        let target = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try png.write(to: target)
    }

    static func checkBrandMark() {
        for dark in [false, true] {
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let rect = NSRect(x: 0, y: 0, width: 64, height: 64)
                NSGraphicsContext.current!.cgContext.clear(rect)
                SuishouBrand.mark.draw(in: rect)
                for x in [2, 13, 51, 62] { precondition(bitmap.colorAt(x: x, y: 32)!.alphaComponent == 0) }
                for x in [8, 55] {
                    let ink = bitmap.colorAt(x: x, y: 32)!
                    precondition(ink.alphaComponent > 0.7 && (ink.redComponent > 0.5) == dark)
                }
                // Check both ends of the rising stroke. A dot or a vertically
                // inverted AppKit drawing must not pass this test.
                for (x, y) in [(16, 36), (25, 27), (34, 39), (46, 23)] {
                    let blue = bitmap.colorAt(x: x, y: y)!
                    precondition(blue.alphaComponent > 0.9 && blue.blueComponent > blue.redComponent + 0.3)
                }
                precondition(bitmap.colorAt(x: 46, y: 40)!.alphaComponent == 0)
            }
        }
        print("PASS transparent in-app mark in both appearances")
    }

    static func convertedImageDetails() async throws {
        func editor(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews {
                if let found = editor(in: child) { return found }
            }
            return nil
        }
        let file = temp.appendingPathComponent("detail/captures.json")
        let store = CaptureStore(fileURL: file)
        // A portrait screenshot with distinctive bands at both ends.
        let image = NSImage(size: NSSize(width: 300, height: 636), flipped: false) { rect in
            NSColor(srgbRed: 0, green: 0.72, blue: 0.78, alpha: 1).setFill()
            rect.fill()
            NSColor.white.setFill()
            rect.insetBy(dx: 0, dy: 48).fill()
            NSColor.systemGray.setFill()
            for index in 0..<13 {
                NSRect(x: 20, y: 78 + index * 39, width: index % 3 == 2 ? 132 : 250, height: 9).fill()
            }
            return true
        }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let path = temp.appendingPathComponent("portrait.png")
        try png.write(to: path)
        let title = "截图 · 2026年12月25日 10:11"
        let frame = NSRect(x: -15000, y: -15000, width: 346, height: 564)
        let attachments: [CaptureAttachment] = [.files([path]), .image(png), .files([path, path])]
        for (index, attachment) in attachments.enumerated() {
            let capture = store.add(title, kindOverride: .article, attachment: attachment, origin: .phoneScreenshot)!
            for category: CaptureCategory in [.idea, .task, .collection, .task, .idea, .collection] {
                precondition(store.setCategory(category, for: capture.id))
                let saved = CaptureStore(fileURL: file).records.first { $0.id == capture.id }!
                precondition(saved.category == category && saved.attachment == attachment && saved.dueDate == nil)
                precondition(saved.text == title)
            }
            for category: CaptureCategory in [.idea, .task, .collection] where index == 0 || category == .idea {
                precondition(store.setCategory(category, for: capture.id))
                let record = store.records.first { $0.id == capture.id }!
                let session = InboxDetailSession()
                let detail = Group {
                    if category == .idea {
                        MacMemoEditor(id: record.id, initialDate: record.createdAt, store: store,
                                      convert: { _ in }, close: {})
                    } else {
                        InboxDetailPane(record: record, store: store, toggleCompletion: { _ in }, close: {})
                    }
                }.environmentObject(session)
                let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSAppearance(named: index == 1 ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: detail)
                window.contentView = host
                window.setContentSize(frame.size)
                window.orderBack(nil)
                let limit = ContinuousClock.now + .seconds(8)
                var loaded = false
                while !loaded, ContinuousClock.now < limit {
                    if let web = editor(in: host), !web.isLoading,
                       let text = try? await web.evaluateJavaScript("currentMarkdown()") as? String {
                        loaded = text == (category == .idea ? title : "")
                    }
                    try await Task.sleep(for: .milliseconds(40))
                }
                precondition(loaded, "Converted detail content missing")
                let name = "attachment-\(index)-\(category.rawValue)"
                let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
                var visible = false
                repeat {
                    try await Task.sleep(for: .milliseconds(150))
                    try writeSnapshot(host, name: name)
                    let bitmap = NSBitmapImageRep(data: try Data(contentsOf: output))!
                    // Both edges of the column should show the top band close
                    // to the title, including two references to the same file.
                    visible = [0.20, 0.80].allSatisfy { fraction in
                        let x = Int(CGFloat(bitmap.pixelsWide) * fraction)
                        return (bitmap.pixelsHigh / 6 ... bitmap.pixelsHigh / 3).contains { y in
                            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                            // The display profile can shift the absolute channel values.
                            return min(pixel.greenComponent, pixel.blueComponent) - pixel.redComponent > 0.28
                        }
                    }
                } while !visible && ContinuousClock.now < limit
                precondition(visible, "Preview too small, clipped, missing or pinned to bottom: \(name)")
            }
        }
        print("PASS screenshot and gallery retained across every note, task and bookmark conversion and reopen")
    }

    static func imageCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try Data(contentsOf: Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("Brand/NevenNoteSelected.png"))
        let jpeg = NSBitmapImageRep(data: png)!.representation(using: .jpeg, properties: [:])!
        for (bytes, type) in [(png, NSPasteboard.PasteboardType.png), (jpeg, .init("public.jpeg"))] {
            let file = try ClipboardPreview.temporaryImageFile(bytes, type: nil)
            let view = AttachmentImageView(source: file, pasteboard: board)
            view.image = NSImage(size: NSSize(width: 8, height: 8))
            guard let menu = view.menu, menu.items.map(\.title) == ["复制图片"] else {
                fatalError("Missing image preview action")
            }
            menu.performActionForItem(at: 0)
            try FileManager.default.removeItem(at: file.deletingLastPathComponent())
            precondition(board.data(forType: type) == bytes && board.data(forType: .png) != nil)
            precondition(board.string(forType: .fileURL) == nil)
            let revision = board.changeCount
            precondition(!AttachmentPasteboard.writeImage(at: file, to: board))
            precondition(board.changeCount == revision)
        }
        // Simulate a gallery with an unavailable file and an audio attachment
        // before two image pages. The panel is never ordered on screen.
        let first = temp.appendingPathComponent("first.png")
        let second = temp.appendingPathComponent("second.jpg")
        let sound = temp.appendingPathComponent("audio.m4a")
        try png.write(to: first)
        try jpeg.write(to: second)
        try Data().write(to: sound)
        let pages = AttachmentPreview.galleryEntries([sound, first, temp.appendingPathComponent("missing.png"), second])
        precondition(pages.map(\.index) == [1, 3])
        let panel = OutsideDismissPreview.Panel(contentRect: NSRect(x: 0, y: 0, width: 840, height: 500),
                                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        func click(_ type: NSEvent.EventType, _ point: NSPoint, control: Bool = false) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? [.control] : [],
                               timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let center = NSPoint(x: 420, y: 250)
        let right = click(.rightMouseDown, center)
        precondition(panel.imageMenu(for: right) == nil)
        var revealed: URL?
        var removed: Int?
        for entry in pages {
            let actions = AttachmentImageActions(
                copyImage: { precondition(AttachmentPasteboard.writeImage(at: entry.url, to: board)) },
                copyFile: { precondition(AttachmentPasteboard.writeFile(entry.url, to: board)) },
                reveal: { revealed = entry.url }, remove: { removed = entry.index })
            panel.imagePage = AttachmentImageView(source: entry.url, actions: actions)
            guard let menu = panel.imageMenu(for: right) else { fatalError("Missing enlarged image menu") }
            precondition(menu.items.map(\.title) == actions.commands.map(\.rawValue))
            for (item, command) in zip(menu.items, actions.commands) {
                precondition(item.image === command.icon.template(16))
            }
            if #available(macOS 15, *) {
                precondition(menu.items.filter { !$0.isAlternate }.map(\.title) == ["复制", "在 Finder 中显示", "移除附件"])
            }
            precondition(panel.imageMenu(for: click(.leftMouseDown, center, control: true)) === menu)
            precondition(panel.imageMenu(for: click(.rightMouseDown, NSPoint(x: 2, y: 2))) === menu)
            precondition(panel.imageMenu(for: click(.leftMouseDown, center)) == nil)
            menu.performActionForItem(at: 0)
            precondition(board.data(forType: entry.index == 1 ? .png : .init("public.jpeg")) == (entry.index == 1 ? png : jpeg))
            menu.performActionForItem(at: 1)
            precondition(board.string(forType: .fileURL) != nil)
            menu.performActionForItem(at: 2)
            menu.performActionForItem(at: 3)
            precondition(revealed == entry.url && removed == entry.index)
        }
        panel.imagePage = nil
        precondition(panel.imageMenu(for: right) == nil)
        print("PASS preview menu copies original PNG/JPEG, preserves attachment indices, handles secondary clicks")
    }

    static func selectionDrafts() async throws {
        let root = temp.appendingPathComponent("selection")
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let quick = QuickCaptureController(store: store)
        let archive = store.localDirectory.appendingPathComponent("quick-drafts.json")
        let link = URL(string: "https://example.org/reference")!
        let passage = SelectedPassage("明天确认设计 🌿\n第二段", application: "测试网页", url: link)!
        var changes = 0
        store.onLocalSyncChange = { changes += 1 }
        precondition(quick.prepareSelection(passage))
        precondition(!FileManager.default.fileExists(atPath: archive.path))
        quick.close()
        precondition(!quick.hasDraft && !FileManager.default.fileExists(atPath: archive.path))

        quick.categoryOverride = .task
        quick.draft = "保留原先任务"
        let today = Calendar.current.startOfDay(for: Date())
        quick.setTaskSchedule(.init(date: today, precision: .allDay))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("第一段", forType: .string)
        board.setString(link.absoluteString, forType: .URL)
        var problem: NSString?
        let service = SelectionCapture(present: quick.prepareSelection)
        service.captureSelection(board, userData: nil, error: &problem)
        precondition(problem == nil && quick.draft.hasPrefix("第一段") && quick.draft.hasSuffix(link.absoluteString))
        precondition(quick.categoryOverride == .idea && quick.calendarDate == nil)
        quick.draft = "保留编辑过的划词"
        quick.close()
        precondition(quick.draft == "保留原先任务" && quick.calendarDate == today)
        precondition(quick.prepareSelection(passage))
        precondition(quick.draft == passage.draftText && store.records.isEmpty && changes == 0)

        // Render and click only this isolated panel. No accessibility permission,
        // global shortcut, foreground app, or general pasteboard is involved.
        let host = NSHostingView(rootView: QuickCaptureView(controller: quick))
        let rect = NSRect(x: -15000, y: -15000, width: 514, height: 152 + quick.editorHeight)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(rect.size)
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        try writeSnapshot(host, name: "selection-review")
        func input(_ view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView { return editor }
            for child in view.subviews {
                if let found = input(child) { return found }
            }
            return nil
        }
        guard let editor = input(host), editor.string == passage.draftText else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        window.makeFirstResponder(nil)
        let focusStart = ContinuousClock.now
        precondition(quick.focusEditor(in: window, caret: 0))
        precondition(window.firstResponder === editor && editor.selectedRange().location == 0)
        print("PASS quick capture synchronous focus on mounted panel", focusStart.duration(to: .now))
        editor.insertText("核对后：", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        precondition(quick.draft == "核对后：" + passage.draftText && store.records.isEmpty && changes == 0)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: NSPoint(x: rect.width - 50, y: 27),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!)
            try await Task.sleep(for: .milliseconds(70))
        }
        precondition(quick.savedCategory == .idea, "The confirm button must commit the selection")
        quick.save()
        guard let note = store.records.first, store.records.count == 1, changes == 1 else {
            print("FAIL selection confirmation", store.records.count, changes)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        precondition(note.origin == .macSelection && note.category == .idea && note.link == link && note.dueDate == nil)
        precondition(note.quickMemoText == "核对后：" + passage.draftText)
        let reopened = QuickCaptureController(store: store)
        reopened.prepareDraft(category: nil, date: nil)
        precondition(reopened.draft == "保留原先任务" && reopened.calendarDate == today)
        precondition(reopened.saveDraft()?.origin == .macQuick)
        reopened.prepareDraft(category: nil, date: nil)
        precondition(reopened.draft == "保留编辑过的划词" && reopened.selectionDraftID != nil)
        let revised = reopened.saveDraft()!
        precondition(revised.origin == .macSelection && revised.link == nil)
        precondition(reopened.prepareSelection(passage))
        reopened.categoryOverride = .task
        let task = reopened.saveDraft()!
        precondition(task.category == .task && task.dueDate != nil && task.origin == .macSelection)
        precondition(reopened.prepareSelection(passage))
        reopened.categoryOverride = .collection
        precondition(reopened.saveDraft()?.category == .collection)

        let count = store.records.count
        let another = QuickCaptureController(store: store)
        precondition(another.prepareSelection(SelectedPassage("单行选文", application: nil, url: nil)!))
        let single = NSHostingView(rootView: QuickCaptureView(controller: another))
        window.contentView = single
        window.setContentSize(rect.size)
        try await Task.sleep(for: .milliseconds(300))
        let line = input(single)!
        line.setSelectedRange(NSRange(location: line.string.utf16.count, length: 0))
        line.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(another.draft == "单行选文\n" && store.records.count == count)
        line.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(!another.hasDraft && store.records.count == count)
        another.prepareDraft(category: nil, date: nil)
        precondition(another.draft == "单行选文\n")
        precondition(another.prepareSelection(passage))
        precondition(another.draft == passage.draftText && store.records.count == count)
        print("PASS selection review, no initial write, edit before saving once, origin, task, collection and draft recovery")
    }

    static func inlineDrafts() async throws {
        let root = temp.appendingPathComponent("inline")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let models = InboxClassificationStore(directory: root)
        let topic = models.addTopic("工作", to: "task.topics", in: .task)!
        let today = Calendar.current.startOfDay(for: .now)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        let legacy = QuickCaptureController(store: store, classifications: models)
        legacy.draft = "全局窗口独立草稿"
        legacy.prepareDraft(category: .task, date: today, topicID: topic)
        legacy.draft = "明天下午三点和团队确认方案\n附上新报价"
        let archiveURL = root.appendingPathComponent("quick-drafts.json")
        var oldArchive = try JSONSerialization.jsonObject(with: Data(contentsOf: archiveURL)) as! [String: Any]
        oldArchive.removeValue(forKey: "usesInlineDrafts")
        try JSONSerialization.data(withJSONObject: oldArchive).write(to: archiveURL, options: .atomic)

        let global = QuickCaptureController(store: store, classifications: models)
        let inline = global.inlineController
        precondition(global.draft == "全局窗口独立草稿")
        precondition(inline.hasDraft(category: .task, date: today, topicID: topic))
        inline.prepareDraft(category: .task, date: today, topicID: topic)
        precondition(inline.visibleDeadline != nil && inline.destinationID == topic)
        inline.prepareDraft(category: .task, date: tomorrow, topicID: topic)
        precondition(!inline.hasDraft)
        inline.draft = "明天的另一条"
        inline.prepareDraft(category: .task, date: today)
        precondition(!inline.hasDraft && inline.destinationID == nil)
        inline.prepareDraft(category: .task, date: today, topicID: topic)
        let saved = inline.saveDraft()!
        precondition(saved.category == .task && saved.taskMarkdown == "附上新报价")
        precondition(Calendar.current.isDate(saved.dueDate!, inSameDayAs: tomorrow))
        precondition(models.topicID(for: saved) == topic && !inline.hasDraft)
        precondition(inline.calendarDate == today && inline.destinationID == topic)
        inline.draft = "第二条"
        precondition(Calendar.current.isDate(inline.saveDraft()!.dueDate!, inSameDayAs: today))

        inline.prepareDraft(category: .task, date: nil, topicID: topic, undated: true)
        let undatedTitle = "汇总明天到场的人数"
        inline.draft = undatedTitle
        precondition(inline.visibleDeadline == nil && !inline.hasDraft(category: .task, date: nil, topicID: topic))
        inline.prepareDraft(category: .task, date: nil, topicID: topic)
        precondition(!inline.hasDraft && inline.hasDraft(category: .task, date: nil, topicID: topic, undated: true))
        inline.draft = "明天联系客户"
        precondition(inline.visibleDeadline != nil)
        inline.prepareDraft(category: .task, date: nil, topicID: topic, undated: true)
        precondition(inline.draft == undatedTitle && inline.visibleDeadline == nil)
        let undated = inline.saveDraft()!
        precondition(undated.dueDate == nil && undated.taskDisplayTitle == undatedTitle && models.topicID(for: undated) == topic)
        inline.draft = "讨论明天的安排"
        precondition(inline.visibleDeadline == nil)
        inline.setTaskSchedule(.init(date: today, precision: .allDay))
        precondition(inline.saveDraft()!.dueDate == today)
        inline.prepareDraft(category: .task, date: nil, topicID: topic)
        precondition(inline.draft == "明天联系客户" && inline.saveDraft()!.dueDate == tomorrow)
        print("PASS undated task and automatic drafts stay independent, including consecutive saves and manual overrides")

        let literal = "任务：明天讨论\n\n- [ ] 保留 Markdown\nhttps://example.org"
        inline.prepareDraft(category: .idea, date: nil)
        inline.draft = literal
        precondition(inline.previewLink != nil && inline.visibleDeadline == nil)
        inline.prepareDraft(category: .collection, date: nil)
        let file = root.appendingPathComponent("附件.txt")
        try Data("测试".utf8).write(to: file)
        inline.pasteFiles([file])
        inline.prepareDraft(category: .idea, date: nil)
        for _ in 0..<150 where inline.selectingAttachments { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!inline.selectingAttachments && inline.attachment == nil && inline.draft == literal)
        let note = inline.saveDraft()!
        precondition(note.category == .idea && note.quickMemoText == literal && note.dueDate == nil)

        let restored = QuickCaptureController(store: store, classifications: models)
        precondition(restored.draft == global.draft)
        let reopened = restored.inlineController
        reopened.prepareDraft(category: .collection, date: nil)
        precondition(reopened.hasDraft && reopened.draft.isEmpty && reopened.attachment?.count == 1)
        precondition(reopened.saveDraft()?.category == .collection)
        reopened.prepareDraft(category: .task, date: tomorrow, topicID: topic)
        precondition(reopened.draft == "明天的另一条")

        // Simulate an old menu-bar draft alongside an existing global draft.
        restored.prepareDraft(category: .task, date: nil)
        restored.draft = "菜单栏的新建记录"
        let relaunched = QuickCaptureController(store: store, classifications: models)
        precondition(relaunched.draft == "菜单栏的新建记录")
        precondition(!relaunched.inlineController.hasDraft(category: .task, date: nil, topicID: nil))
        relaunched.prepareDraft(category: nil, date: nil)
        precondition(relaunched.draft == "全局窗口独立草稿")
        precondition(relaunched.categoryOverride == .idea)
        let globalLiteral = "任务 明天给供应商打电话 https://example.com"
        relaunched.draft = globalLiteral
        precondition(!relaunched.isTaskDraft && relaunched.visibleDeadline == nil)
        let plainNote = relaunched.saveDraft()
        precondition(plainNote?.category == .idea && plainNote?.quickMemoText == globalLiteral)
        relaunched.prepareDraft(category: nil, date: nil)
        precondition(relaunched.draft == "菜单栏的新建记录" && relaunched.categoryOverride == .task)
        precondition(!relaunched.hasDraft(category: .task, date: nil, topicID: nil))
        precondition(relaunched.saveDraft()?.category == .task)
        relaunched.prepareDraft(category: nil, date: nil)
        precondition(relaunched.draft.isEmpty && relaunched.categoryOverride == .idea)
        relaunched.categoryOverride = .task
        relaunched.draft = "明天给供应商打电话"
        precondition(relaunched.visibleDeadline != nil && relaunched.saveDraft()?.dueDate != nil)
        relaunched.categoryOverride = .collection
        relaunched.draft = "明天读完这篇文章"
        precondition(relaunched.saveDraft()?.category == .collection)

        // Simulate a classification failure after the record itself has committed.
        let topicsURL = root.appendingPathComponent("classifications.json")
        let valid = try Data(contentsOf: topicsURL)
        let tasks = relaunched.inlineController
        tasks.prepareDraft(category: .task, date: nil, topicID: topic)
        tasks.draft = "分类写入失败时保留原文"
        let inlineURL = root.appendingPathComponent("inline-drafts.json")
        let beforeCommit = try Data(contentsOf: inlineURL)
        try Data("invalid".utf8).write(to: topicsURL, options: .atomic)
        let first = tasks.saveDraft()!
        precondition(tasks.filingWarning != nil && !tasks.hasDraft && models.topicID(for: first) == nil)
        // If the process died before draft cleanup, a failed filing retry must not
        // turn an already committed record back into an editable input.
        try beforeCommit.write(to: inlineURL, options: .atomic)
        let interrupted = QuickCaptureController(store: store, classifications: models).inlineController
        interrupted.prepareDraft(category: .task, date: nil, topicID: topic)
        precondition(!interrupted.hasDraft)
        try valid.write(to: topicsURL, options: .atomic)
        tasks.draft = "继续输入不覆盖前一条"
        let second = tasks.saveDraft()!
        precondition(first.id != second.id && tasks.filingWarning == nil && models.topicID(for: second) == topic)
        precondition(store.records.contains { $0.id == first.id && $0.text == "分类写入失败时保留原文" })
        precondition(store.records.contains { $0.id == second.id && $0.text == "继续输入不覆盖前一条" })
        print("PASS isolated inline and panel drafts, one-time migration, context restoration, consecutive tasks, Markdown, delayed attachments and filing failure")
    }

    // Exercise the actual list/diary entry points, not just the controller.
    static func inspectInline(_ name: String, window: NSWindow, store: CaptureStore,
                              global: QuickCaptureController, journalDay: String) async throws {
        let point: NSPoint
        let text: String
        let category: CaptureCategory?
        switch name {
        case "today": (point, text, category) = (.init(x: 369, y: 77), "安排团队复盘", .task)
        case "undated": (point, text, category) = (.init(x: 369, y: 77), "汇总明天到场的人数", .task)
        case "notes-narrow": (point, text, category) = (.init(x: 140, y: 117), "春日计划", .idea)
        case "collection": (point, text, category) = (.init(x: 350, y: 76), "明天的收藏", .collection)
        case "journal-light": (point, text, category) = (.init(x: 695, y: window.contentLayoutRect.height - 28), "傍晚出门散步。", nil)
        default: return
        }
        func click(_ point: NSPoint) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: .init(x: point.x, y: 620 - point.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        func open() async throws -> NSTextView {
            try await click(point)
            for _ in 0..<80 {
                if let editor = window.firstResponder as? NSTextView, editor.isEditable,
                   editor.window === window, !editor.isFieldEditor,
                   editor.delegate is CaptureTextEditor.Coordinator { return editor }
                try await Task.sleep(for: .milliseconds(25))
            }
            print("FAIL inline focus", name)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let count = store.records.count
        let initial = try await open()
        initial.insertText(text, replacementRange: initial.selectedRange())
        initial.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        for _ in 0..<80 where initial.window != nil { try await Task.sleep(for: .milliseconds(25)) }
        guard initial.window == nil, store.records.count == count else {
            print("FAIL inline Esc", name, type(of: initial), initial.window != nil, store.records.count - count)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let editor = try await open()
        guard editor.string == text, !global.hasDraft else {
            print("FAIL inline restoration", name, type(of: editor), editor.string.count, global.hasDraft)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        if category == .idea {
            editor.setSelectedRange(.init(location: (text as NSString).length, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            editor.insertText("- [ ] 准备花盆", replacementRange: editor.selectedRange())
        }
        try await Task.sleep(for: .milliseconds(180))
        try writeSnapshot(window.contentView!, name: name + "-inline")
        if category == .idea {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        } else {
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        try await Task.sleep(for: .milliseconds(420))
        if let category {
            for _ in 0..<40 where store.records.count == count { try await Task.sleep(for: .milliseconds(25)) }
            guard store.records.count == count + 1,
                  let record = store.records.first(where: { $0.category == category && $0.text.contains(text) }) else {
                print("FAIL inline save", name, store.records.count - count, editor.string.count)
                try writeSnapshot(window.contentView!, name: name + "-save-failure")
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            if name == "undated" {
                precondition(record.dueDate == nil && record.taskDisplayTitle == text)
                try writeSnapshot(window.contentView!, name: "undated-saved")
            } else if category == .task {
                precondition(record.dueDate.map(Calendar.current.isDateInToday) == true)
                precondition(window.firstResponder === editor && editor.string.isEmpty)
                let body = "一并确认预算和时间"
                editor.insertText("继续编辑测试\n" + body, replacementRange: editor.selectedRange())
                try await Task.sleep(for: .milliseconds(120))
                try await click(.init(x: 580, y: 125))
                func detail(in view: NSView) -> WKWebView? {
                    if let web = view as? WKWebView { return web }
                    for child in view.subviews {
                        if let web = detail(in: child) { return web }
                    }
                    return nil
                }
                var opened = false
                for _ in 0..<100 {
                    if let web = detail(in: window.contentView!), !web.isLoading,
                       let actual = try? await web.evaluateJavaScript("currentMarkdown()") as? String,
                       actual == body { opened = true; break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                guard opened, store.records.count == count + 2, editor.window == nil else {
                    try writeSnapshot(window.contentView!, name: "failure-detail")
                    print("FAIL transfer to detail")
                    throw CocoaError(.validationMissingMandatoryProperty)
                }
                print("PASS consecutive task creation and inline Markdown handoff to detail")
            } else if category == .idea {
                precondition(record.unifiedNoteText == text + "\n- [ ] 准备花盆")
            }
        } else {
            let diary = JournalDocumentStore(directory: temp)
            precondition(diary.days[journalDay]?.items.filter { $0.text == text }.count == 1)
            precondition(store.records.count == count)
        }
        print("PASS inline focus, Esc, draft recovery and save", name)
    }

    private struct FilterFixture: View {
        let sections: [InboxClassificationSection]
        let changed: (BrowseFilterSelection) -> Void
        @State private var filter = BrowseFilterSelection(category: .task, selection: nil, time: nil)

        var body: some View {
            BrowseFilterPanel(category: .task, sections: sections, filter: filter, accent: SuishouTheme.accent) { next in
                filter = next
                changed(next)
            }
            .background(SuishouTheme.paper)
        }
    }

    private static func inspectBrowsePanel() async throws {
        let sections = InboxClassificationSection.standard([
            .init(id: "task.topics", name: "项目", collapsed: true, items: [
                .init(id: "notes", name: "随手记"), .init(id: "work", name: "工作"), .init(id: "life", name: "生活")
            ])
        ], .task)
        var current = BrowseFilterSelection(category: .task, selection: nil, time: nil)
        let host = NSHostingView(rootView: FilterFixture(sections: sections) { current = $0 })
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(.init(x: -15000, y: -15000))
        window.orderBack(nil)
        defer { window.close() }
        let mouse = dragEvents(in: window)
        func click(_ x: CGFloat, topic: Bool, expecting title: String) async throws {
            let point = CGPoint(x: x, y: topic ? 25 : host.bounds.height - 25)
            try await mouse(.leftMouseDown, point)
            try await mouse(.leftMouseUp, point)
            guard current.title(in: sections) == title else {
                try writeSnapshot(host, name: "failed-browse-filter")
                print("FAIL expected \(title), got \(current.title(in: sections))")
                throw CocoaError(.validationMissingMandatoryProperty)
            }
        }
        try await Task.sleep(for: .milliseconds(200))
        try await click(120, topic: false, expecting: "今天")
        try await click(209, topic: true, expecting: "今天 · 随手记")
        try writeSnapshot(host, name: "browse-filter")
        try await click(120, topic: false, expecting: "随手记")
        try await click(120, topic: false, expecting: "今天 · 随手记")
        try await click(268, topic: true, expecting: "今天 · 工作")
        try await click(67, topic: true, expecting: "今天")
        try await click(67, topic: false, expecting: "全部待办")
        print("PASS AppKit live overview and project selection, switching and independent clearing")
    }

    static func calendarFilters() {
        var environment = EnvironmentValues()
        for (scheme, colors) in [(ColorScheme.light, [0x4269e1, 0xd94045, 0x6c6d72]),
                                 (.dark, [0x86a7ff, 0xff7777, 0xaaa9ae])] {
            environment.colorScheme = scheme
            let actual = [RecordTimeColor.scheduled, RecordTimeColor.overdue, RecordTimeColor.metadata].map { tone in
                let rgb = tone.resolve(in: environment)
                return [rgb.red, rgb.green, rgb.blue].reduce(0) { $0 * 256 + Int(($1 * 255).rounded()) }
            }
            precondition(actual == colors)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (month, day) in [(3, 8), (11, 1), (1, 1)] {
            let now = calendar.date(from: .init(year: 2026, month: month, day: day, hour: 12))!
            let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
            var notes = [Capture]()
            for offset in [-400, -365, -95, -90, -30, -29, -7, -6, -1, 0, 1, 2, 7, 8] {
                let date = calendar.date(byAdding: .day, value: offset, to: now)!
                let start = calendar.startOfDay(for: date)
                let end = calendar.date(byAdding: .day, value: 1, to: start)!
                for time in [start, end.addingTimeInterval(-1)] {
                    var row = Capture(id: UUID(), text: "测试", kind: .task, link: nil, createdAt: time,
                                      dueDate: time, completed: false, updatedAt: time)
                    let color = offset < 0 ? RecordTimeColor.overdue : RecordTimeColor.scheduled
                    precondition(row.deadlineColor(now: now, calendar: calendar) == color)
                    precondition(InboxSmartFilter.taskToday.matches(row, hasTopic: false, dates: dates) == (offset <= 0))
                    precondition(InboxSmartFilter.taskTomorrow.matches(row, hasTopic: false, dates: dates) == (offset == 1))
                    precondition(InboxSmartFilter.taskNextSeven.matches(row, hasTopic: false, dates: dates) == (1...7).contains(offset))
                    row.kind = .thought
                    precondition(row.deadlineColor(now: now, calendar: calendar) == RecordTimeColor.metadata)
                    for window in [HistoryWindow.today, .yesterday, .week, .month] {
                        let expected = window.contains(time, now: now, calendar: calendar)
                        precondition(window.glyphFilter.matches(row, hasTopic: false, dates: dates) == expected)
                    }
                    if offset <= 0 { notes.append(row) }
                }
            }
            let groups = QuickMemoPeriod.groups(notes, now: now, calendar: calendar,
                                                 separatesToday: true, separatesYesterday: true)
            precondition(groups.flatMap(\.records).map(\.id) == notes.reversed().map(\.id))
            for group in groups {
                for row in group.records {
                    let date = row.createdAt
                    let expected: QuickMemoPeriod = calendar.isDate(date, inSameDayAs: now) ? .today :
                        HistoryWindow.yesterday.contains(date, now: now, calendar: calendar) ? .yesterday :
                        .containing(date, now: now, calendar: calendar)
                    precondition(group.period == expected)
                }
            }
        }
        print("PASS local date filters, daylight saving transitions and month/year grouping")
    }

    // Exercise the production sheet and handoff with a local protocol fixture.
    // The snapshot build injects this offline client in every InboxView.
    static var dragClient: CodexTaskHandoff!
    static var dragOpens: [URL] = []
    static let dragSuite = "Neven.DropTests." + UUID().uuidString

    static func checkDropRanking(_ choices: [CodexDestination]) {
        precondition(choices.count == 4)
        let ranked = CodexDropHistory.ranked([choices[0]] + choices, prior: choices[3])
        precondition(ranked == [choices[3], choices[0], choices[1], choices[2]])
        print("PASS Codex topic binding, recent successful use, four distinct destinations")
    }

    static func prepareDrop(_ topic: String) async throws {
        let root = temp.appendingPathComponent("drop")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: dragSuite)!
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/CodexTaskProtocol.py")
        let client = CodexTaskClient(executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-B", script.path], environment: ["NEVEN_TEST_DIR": root.path,
                "HOME": root.path, "CODEX_HOME": root.path, "PATH": "/usr/bin:/bin"])
        let choices = try await Task.detached { try client.choices(search: "") }.value
        checkDropRanking(choices)
        defaults.set(try JSONEncoder().encode([topic: choices[0]]), forKey: "tasks.codex.destinations.v1")
        dragClient = CodexTaskHandoff(defaults: defaults, client: client) { dragOpens.append($0); return true }
    }

    static func dragEvents(in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) -> (NSEvent.EventType, CGPoint) async throws -> Void {
        { kind, point in
            let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(55))
        }
    }

    static func inspectFiling(_ filter: InboxSmartFilter, clipboard: ClipboardStore) async throws {
        let category = filter.category
        let root = temp.appendingPathComponent("filing-" + category.rawValue)
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let models = InboxClassificationStore(directory: root)
        let section = category.rawValue + ".topics"
        let topic = models.addTopic("旅行", to: section, in: category)!
        let record = store.add("出行计划", kindOverride: category.kind(for: "出行计划"),
                               formattedBody: ("出行计划", "地图与行程"))!
        let session = InboxDetailSession()
        let view = InboxView(store: store, quickCapture: QuickCaptureController(store: store, classifications: models),
                             classifications: models, audioTranscription: AutomaticAudioTranscription(store: store, detailSession: session),
                             detailSession: session, clipboardStore: clipboard, openClipboardHistory: {},
                             weekRequest: .constant(nil), inboxRequest: .constant(nil), module: category.rawValue,
                             selections: [category: filter.rawValue])
        // Measure the actual topic: bookmarks also have a media-type section.
        final class Target {
            var areas: [String: InboxRecordDropArea] = [:]
            var id = ""
            var frame: CGRect { areas[id]?.frame ?? .zero }
        }
        let target = Target()
        target.id = topic
        let host = NSHostingView(rootView: view.onPreferenceChange(InboxRecordDropAreas.self) {
            target.areas = $0
        })
        let frame = NSRect(x: -15000, y: -15000, width: 1050, height: 620)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setContentSize(frame.size)
        window.orderBack(nil)
        for _ in 0..<100 {
            if let frame = target.areas[filter.rawValue]?.frame, !frame.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let unfiledFrame = target.areas[filter.rawValue]?.frame, !unfiledFrame.isEmpty else {
            try writeSnapshot(host, name: "missing-unfiled-" + category.rawValue)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        precondition(models.effectiveSelection(in: category, selection: filter.rawValue) == filter.rawValue)
        precondition(models.counts(for: [record], in: category)[filter.rawValue] == nil)
        precondition(!models.deleteItem(filter.rawValue, in: category))
        precondition(!models.rename(filter.rawValue, to: "重命名", in: category))
        let groups = models.sections(in: category)
        precondition(groups[0].isOverview && groups[1].isUnfiledSection && groups[1].isHeaderless)
        precondition(groups[1].items.map(\.id) == [filter.rawValue])
        let headers = groups.filter { !$0.isHeaderless && !$0.collapsed }
        for group in headers { models.toggleSection(group.id, in: category) }
        try await Task.sleep(for: .milliseconds(300))
        precondition(target.frame.isEmpty)
        guard let pinned = target.areas[filter.rawValue]?.frame, !pinned.isEmpty,
              pinned.minY < unfiledFrame.minY else { throw CocoaError(.validationMissingMandatoryProperty) }
        try writeSnapshot(host, name: "standalone-collapsed-" + category.rawValue)
        print("PASS unfiled remains visible with all sections collapsed", category.rawValue)
        if category == .task { return }
        for group in headers { models.toggleSection(group.id, in: category) }
        try await Task.sleep(for: .milliseconds(300))
        // The header can wrap when the note column is narrow. Target the
        // first real drag surface, independent of the chosen column width.
        let points = stride(from: 110, through: 248, by: 4).map { CGPoint(x: 405, y: frame.height - CGFloat($0)) }
        guard let start = points.first(where: { host.hitTest(host.superview?.convert($0, from: nil) ?? $0) is InboxRecordDragSurface.Surface }),
              let surface = host.hitTest(host.superview?.convert(start, from: nil) ?? start) as? InboxRecordDragSurface.Surface,
              !target.frame.isEmpty else {
            try writeSnapshot(host, name: "missing-drop-" + category.rawValue)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let destination = CGPoint(x: target.frame.midX, y: frame.height - target.frame.midY)
        let folderHeader = target.frame.midY - target.frame.height
        let overview = CGPoint(x: destination.x, y: frame.height - 106)
        let mouse = dragEvents(in: window)
        try await mouse(.leftMouseDown, start)
        try await mouse(.leftMouseDragged, destination)
        surface.cancelOperation(nil)
        try await mouse(.leftMouseUp, destination)
        try await mouse(.leftMouseDown, start)
        try await mouse(.leftMouseDragged, overview)
        try await mouse(.leftMouseUp, overview)
        precondition(models.topicID(for: record) == nil)

        if category == .idea {
            models.toggleSection(section, in: category)
            for _ in 0..<40 where !target.frame.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
            precondition(target.frame.isEmpty)
        }
        try await mouse(.leftMouseDown, start)
        if category == .idea {
            // A collapsed parent should spring open without releasing the row.
            try await mouse(.leftMouseDragged, CGPoint(x: destination.x, y: frame.height - folderHeader))
            for _ in 0..<60 where target.frame.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
            precondition(!target.frame.isEmpty)
        }
        try await mouse(.leftMouseDragged, destination)
        try writeSnapshot(host, name: "filing-" + category.rawValue)
        try await mouse(.leftMouseUp, destination)
        for _ in 0..<100 where models.topicID(for: record) == nil { try await Task.sleep(for: .milliseconds(40)) }
        precondition(InboxClassificationStore(directory: root).topicID(for: record) == topic)
        precondition(!models.includes(record, in: category, selection: filter.rawValue))
        precondition(store.records == [record] && dragClient.request == nil)
        print("PASS AppKit left drag, cancellation, smart filter rejection and persistent filing", category.rawValue)

        if category == .idea {
            precondition(models.sections(in: category).first { $0.id == section }?.collapsed == true)
            models.toggleSection(section, in: category)
        }

        // Select the destination and drag the record back to the built-in row.
        // The stored assignment must become nil, never the virtual filter ID.
        try await Task.sleep(for: .milliseconds(300))
        try await mouse(.leftMouseDown, destination)
        try await mouse(.leftMouseUp, destination)
        try await Task.sleep(for: .milliseconds(350))
        let unfiledPoint = CGPoint(x: unfiledFrame.midX, y: frame.height - unfiledFrame.midY)
        try await mouse(.leftMouseDown, start)
        try await mouse(.leftMouseDragged, unfiledPoint)
        try await mouse(.leftMouseUp, unfiledPoint)
        for _ in 0..<60 where models.topicID(for: record) != nil { try await Task.sleep(for: .milliseconds(25)) }
        precondition(InboxClassificationStore(directory: root).includes(record, in: category, selection: filter.rawValue))
        precondition(models.move(record, to: topic))
        try await mouse(.leftMouseDown, unfiledPoint)
        try await mouse(.leftMouseUp, unfiledPoint)
        try await Task.sleep(for: .milliseconds(300))
        print("PASS AppKit return to unfiled without storing a synthetic topic", category.rawValue)

        if category == .idea {
            let a = store.add("路线", kindOverride: .thought)!
            let b = store.add("车票", kindOverride: .thought)!
            try await Task.sleep(for: .milliseconds(350))
            try await mouse(.leftMouseDown, start)
            try await mouse(.leftMouseUp, start)
            let command = dragEvents(in: window, modifiers: .command)
            let second = CGPoint(x: start.x, y: start.y - 58)
            try await command(.leftMouseDown, second)
            try await command(.leftMouseUp, second)
            try await Task.sleep(for: .milliseconds(250))
            // The batch toolbar shifts the selected rows down.
            try await mouse(.leftMouseDown, second)
            try await mouse(.leftMouseDragged, destination)
            try writeSnapshot(host, name: "filing-batch")
            try await mouse(.leftMouseUp, destination)
            for _ in 0..<60 where models.topicID(for: a) == nil { try await Task.sleep(for: .milliseconds(25)) }
            precondition(models.topicID(for: a) == topic && models.topicID(for: b) == topic)
            let batch = models.moveNotes([a.id, b.id], to: nil)!
            precondition(models.includes(a, in: category, selection: filter.rawValue))
            precondition(models.includes(b, in: category, selection: filter.rawValue))
            precondition(models.undoNoteTopicMove(batch, records: store.records))
            precondition(models.topicID(for: a) == topic && models.topicID(for: b) == topic)
            print("PASS AppKit command-select and file multiple notes")
        } else {
            // Reach an initially clipped bookmark destination without dropping the row.
            let extra = store.add("地图", kindOverride: .article)!
            for n in 1...5 { target.id = models.addTopic("清单\(n)", to: section, in: category)! }
            try await Task.sleep(for: .milliseconds(350))
            precondition(target.frame.isEmpty)
            let icon = CGPoint(x: 302, y: start.y)
            try await mouse(.leftMouseDown, icon)
            try await mouse(.leftMouseDragged, CGPoint(x: destination.x, y: 7))
            for _ in 0..<100 where target.frame.height < 30 { try await Task.sleep(for: .milliseconds(35)) }
            guard target.frame.height >= 30 else {
                try writeSnapshot(host, name: "missing-edge")
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            let end = CGPoint(x: target.frame.midX, y: frame.height - target.frame.midY)
            try await mouse(.leftMouseDragged, end)
            try await mouse(.leftMouseUp, end)
            for _ in 0..<60 where models.topicID(for: extra) == nil { try await Task.sleep(for: .milliseconds(25)) }
            precondition(models.topicID(for: extra) == target.id)
            print("PASS AppKit bookmark edge scroll and offscreen filing")
        }
    }

    final class DropRows {
        var frames: [CodexDestination: CGRect] = [:]
    }

    static func inspectLauncherPointer(_ window: NSWindow, center: CGPoint) async throws {
        let offset = LauncherPointer.offset(fromCenter:)
        precondition(offset(.zero) == .zero && offset(CGPoint(x: 120, y: 0)) == .zero)
        let near = offset(CGPoint(x: -42, y: 0))
        let approaching = offset(CGPoint(x: -88, y: 0))
        precondition(abs(near.width + 1.2) < 0.001 && near.height == 0 && approaching.width > near.width && approaching.width < 0)
        precondition(offset(CGPoint(x: 0, y: -40)).height == -1)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        func findSensor(_ view: NSView) -> LauncherPointer.Sensor? {
            if let sensor = view as? LauncherPointer.Sensor { return sensor }
            for subview in view.subviews {
                if let sensor = findSensor(subview) { return sensor }
            }
            return nil
        }
        guard let host = window.contentView, let sensor = findSensor(host) else {
            preconditionFailure("Missing pointer tracking area")
        }
        let frame = sensor.convert(sensor.bounds, to: nil)
        precondition(abs(frame.midX - center.x) <= 1 && abs(frame.midY - center.y) <= 1)
        precondition(sensor.trackingAreas.contains { $0.rect == sensor.bounds && $0.options.contains(.mouseMoved) })
        precondition(sensor.hitTest(.init(x: 80, y: 120)) == nil)
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: center.x - 42, y: center.y),
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        sensor.mouseMoved(with: event)
        try await Task.sleep(for: .milliseconds(280))
        try writeSnapshot(host, name: "launcher-left")
        sensor.mouseExited(with: event)
        try await Task.sleep(for: .milliseconds(350))
        try writeSnapshot(host, name: "launcher-rest")
        print("PASS nearby pointer, non-intercepting launcher and return to center")
    }

    static func inspectDrop(_ window: NSWindow, store: CaptureStore, models: InboxClassificationStore, rows: DropRows) async throws {
        let host = window.contentView!
        let root = temp.appendingPathComponent("drop")
        let record = store.records.first { $0.taskMarkdown?.contains("核对布局") == true }!
        let topic = models.topicID(for: record)
        let initial = store.records
        let task = CGPoint(x: 405, y: 620 - 160)
        let star = CGPoint(x: 1015, y: 77)
        try await inspectLauncherPointer(window, center: star)
        let outside = CGPoint(x: 684, y: 210)
        let mouse = dragEvents(in: window)
        func snapshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(380))
            try writeSnapshot(host, name: "codex-" + name)
        }
        // A click opens an idle conversation; the same control must still
        // accept a task drag after closing it. No agent or model is contacted.
        try await mouse(.leftMouseDown, star)
        try await mouse(.leftMouseUp, star)
        try await snapshot("chat")
        // The list launcher now opens RecallPanel as a sheet. Exercise its
        // actual close control, not the old floating workspace panel.
        guard let sheet = window.attachedSheet, let content = sheet.contentView else {
            preconditionFailure("Missing scoped conversation")
        }
        precondition(dragClient.request == nil)
        try writeSnapshot(content, name: "task-list-conversation")
        let click = dragEvents(in: sheet)
        let close = CGPoint(x: content.bounds.width - 40, y: content.bounds.height - 30)
        try await click(.leftMouseDown, close)
        try await click(.leftMouseUp, close)
        for _ in 0..<30 where window.attachedSheet != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(window.attachedSheet == nil && dragClient.request == nil)
        try await Task.sleep(for: .milliseconds(280))
        try await mouse(.leftMouseDown, task)
        try await mouse(.leftMouseDragged, outside)
        try await snapshot("drag")
        try await mouse(.leftMouseDragged, star)
        try await mouse(.leftMouseDragged, outside)
        try await mouse(.leftMouseUp, outside)
        precondition(dragClient.request == nil)
        try await mouse(.leftMouseDown, task)
        try await mouse(.leftMouseDragged, star)
        for _ in 0..<100 where rows.frames.count < 4 { try await Task.sleep(for: .milliseconds(40)) }
        // A release over a different row than the one that lit up must not send.
        let ordered = rows.frames.values.sorted { $0.midY < $1.midY }
        guard ordered.count == 4 else { throw CocoaError(.validationMissingMandatoryProperty) }
        let from = CGPoint(x: ordered[0].midX, y: host.bounds.height - ordered[0].midY)
        let to = CGPoint(x: ordered[1].midX, y: host.bounds.height - ordered[1].midY)
        try await mouse(.leftMouseDragged, from)
        try await mouse(.leftMouseUp, to)
        precondition(dragClient.request == nil)
        try await mouse(.leftMouseDown, task)
        try await mouse(.leftMouseDragged, star)
        guard let source = host.hitTest(host.superview?.convert(task, from: nil) ?? task) as? InboxRecordDragSurface.Surface else {
            print("FAIL expected task drag surface")
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        source.cancelOperation(nil)
        try await mouse(.leftMouseUp, star)
        precondition(dragClient.request == nil)
        try await mouse(.leftMouseDown, task)
        try await mouse(.leftMouseDragged, outside)
        // Keep the same drag alive from the launcher to a non-default conversation.
        let pill = CGPoint(x: 903, y: 83)
        try await mouse(.leftMouseDragged, pill)
        for _ in 0..<100 where rows.frames.count < 4 { try await Task.sleep(for: .milliseconds(40)) }
        try await snapshot("conversations")
        let targets = rows.frames.sorted { $0.value.midY < $1.value.midY }
        guard targets.count == 4, targets[1].key.title == "移动端输入与交互" else {
            print("FAIL expected four Codex conversations", targets.map { $0.key.title })
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let (destination, row) = targets[1]
        let point = CGPoint(x: row.midX, y: host.bounds.height - row.midY)
        try await mouse(.leftMouseDragged, point)
        try await snapshot("target")
        precondition(dragClient.request == nil)
        try await mouse(.leftMouseUp, point)
        // The drop commits after the detail editor has flushed its pending writes.
        for _ in 0..<80 where dragClient.draft == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        precondition(dragClient.draft?.destination == destination)
        let message = dragClient.draft!.prompt
        precondition(message.contains(record.taskDisplayTitle) && message.contains(record.taskMarkdown!))
        guard case .files(let urls) = record.attachment else { preconditionFailure("Missing fixture attachments") }
        precondition(urls.count == 2 && urls.allSatisfy { message.contains($0.path) })
        precondition(dragClient.preview(record, classifications: models)?.prior == targets[0].key)
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("deliveries.jsonl").path))
        precondition(store.records == initial && models.topicID(for: record) == topic)
        // The fixture shares its handoff with subsequent snapshot windows.
        dragClient.discardDraft()
        precondition(dragClient.draft == nil)
        print("PASS drag to editable draft with attachments")
    }

    // Never contact a real Codex process or launch the desktop app from snapshots.
    static func codexHandoff() async throws {
        let root = temp.appendingPathComponent("codex")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "Neven.CodexTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/CodexTaskProtocol.py")
        let client = CodexTaskClient(executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-B", script.path], environment: ["NEVEN_TEST_DIR": root.path,
                "HOME": root.path, "CODEX_HOME": root.path, "PATH": "/usr/bin:/bin"])
        var opened = [URL]()
        func newHandoff() -> CodexTaskHandoff {
            CodexTaskHandoff(defaults: defaults, client: client) { opened.append($0); return true }
        }
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let models = InboxClassificationStore(directory: root)
        let first = store.add("检查任务列表的滚动性能", kindOverride: .task)!
        let topic = models.addTopic("产品研发", to: "task.topics", in: .task, assigning: first)!
        let handoff = newHandoff()
        var closed = first
        closed.completed = true
        precondition(handoff.preview(closed, classifications: models) == nil)
        let initial = handoff.preview(first, classifications: models)!
        precondition(initial.directDestination == nil)
        precondition(handoff.drop(initial, store: store, classifications: models))
        let request = handoff.request!
        precondition(request.topic == topic && request.prior == nil)
        let sheet = CodexDestinationSheet(request: request, client: client, forget: { handoff.forget(request) }) {
            handoff.confirm(request, store: store, classifications: models, destination: $0, files: $1, remember: $2)
        }
        let host = NSHostingView(rootView: sheet.background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(.init(x: -15000, y: -15000))
        window.orderBack(nil)
        defer { window.close() }
        let choices = try await Task.detached { try client.choices(search: "") }.value
        precondition(choices.count == 1 && choices[0].title == "任务测试")
        let target = choices[0]
        try await Task.sleep(for: .milliseconds(650))
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: .init(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(60))
            }
        }
        try await click(58, host.bounds.height - 177)
        try writeSnapshot(host, name: "codex-destination")
        func confirm(_ sender: CodexTaskHandoff, _ action: CodexTaskRequest, _ destination: CodexDestination) {
            sender.confirm(action, store: store, classifications: models, destination: destination, files: [], remember: true)
        }
        func waitUntil(_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(6)
            while !done() {
                guard ContinuousClock.now < limit else { throw CocoaError(.validationMissingMandatoryProperty) }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        try await click(host.bounds.width - 55, 34)
        precondition(handoff.request == nil)
        precondition(handoff.draft?.destination == target && opened.isEmpty)
        let restored = newHandoff()

        // One unavailable file must block the entire drop, even when another file is ready.
        let paths = ["检查表.md", "报告.txt"].map { root.appendingPathComponent($0) }
        try "测试".write(to: paths[0], atomically: true, encoding: .utf8)
        let missing = store.add("核对文件", kindOverride: .task, attachment: .files(paths))!
        let drop = restored.preview(missing, classifications: models)!
        precondition(restored.drop(drop, into: target, store: store, classifications: models))
        try await waitUntil { restored.errorMessage != nil }
        precondition(restored.draft == nil && restored.request == nil)

        // Dropping on the launcher opens the full picker. Confirmation without
        // explicitly checking any files still carries all of them.
        restored.errorMessage = nil
        try "测试".write(to: paths[1], atomically: true, encoding: .utf8)
        let retry = restored.preview(missing, classifications: models)!
        precondition(restored.drop(retry, into: nil, store: store, classifications: models))
        confirm(restored, restored.request!, target)
        precondition(paths.allSatisfy { restored.draft!.prompt.contains($0.path) })
        precondition(opened.isEmpty)
        print("PASS missing file blocks incomplete draft")
    }

    static func mobileSidebar() async throws {
        let root = temp.appendingPathComponent("mobile-sidebar")
        let folder = root.appendingPathComponent("sync")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = UUID().uuidString, b = UUID().uuidString
        let phonePrefs = UserDefaults(suiteName: a)!, macPrefs = UserDefaults(suiteName: b)!
        defer { phonePrefs.removePersistentDomain(forName: a); macPrefs.removePersistentDomain(forName: b) }
        let phone = CaptureStore(fileURL: root.appendingPathComponent("phone/captures.json"))
        let mac = CaptureStore(fileURL: root.appendingPathComponent("mac/captures.json"))
        let mobile = CaptureFolderSync(store: phone, preferences: phonePrefs)
        func desktop(_ model: InboxClassificationStore) -> CaptureFolderSync {
            let sync = CaptureFolderSync(store: mac, preferences: macPrefs, localBrowseCatalog: { model.browseCatalog },
                                         applyOrder: model.applySidebarOrders, applyMobileTopics: model.applyMobileTopics)
            sync.acceptSidebar = model.acceptSidebar
            return sync
        }
        func exchange(_ sync: CaptureFolderSync) async {
            sync.syncNow()
            await sync.flushPendingChanges()
            guard case .finished = sync.state else { preconditionFailure("Sidebar sync failed: \(sync.state)") }
        }

        mobile.connect(to: folder)
        await mobile.flushPendingChanges()
        let section = try mobile.createSidebarSection("项目", in: .task)
        let topic = try mobile.createSidebarTopic("研发", in: .task, sectionID: section)
        let task = phone.add("确认进度", kindOverride: .task, topicID: topic)!
        await mobile.flushPendingChanges()
        let snapshot = try FileManager.default.contentsOfDirectory(
            at: CaptureFolderExchange.snapshotDirectory(in: folder), includingPropertiesForKeys: nil
        ).first { CaptureFolderExchange.snapshotDevice(at: $0) != nil }!
        let offline = try Data(contentsOf: snapshot)

        let model = InboxClassificationStore(directory: mac.localDirectory)
        let first = desktop(model)
        first.connect(to: folder)
        await first.flushPendingChanges()
        precondition(mac.records.first?.id == task.id && model.topicID(for: task) == topic)
        let restored = InboxClassificationStore(directory: mac.localDirectory)
        precondition(restored.topicID(for: task) == topic)
        precondition(restored.sections(in: .task).first { $0.id == section }?.items.map(\.id) == [topic])
        let reopened = desktop(restored)
        precondition(restored.rename(topic, to: "产品研发", in: .task))
        await exchange(reopened)
        await exchange(mobile)
        let group = mobile.browseCatalog?.sections["task"]?.first { $0.id == section }
        precondition(group?.items == [.init(id: topic, name: "产品研发")])
        let orange = TopicAppearance(icon: "briefcase", color: "orange")
        try mobile.styleSidebarTopic(group!.items[0], in: .task, look: orange)
        await exchange(mobile)
        await exchange(reopened)
        let updated = restored.topics(in: .task).first!
        precondition(updated.name == "产品研发" && updated.symbol == "briefcase" && updated.appearance?.color == "orange")
        precondition(restored.styleTopic(updated, in: .task, look: .init(icon: "book", color: "teal")))
        precondition(!restored.styleTopic(updated, in: .task, look: .init()))
        await exchange(reopened)
        await exchange(mobile)
        let received = mobile.browseCatalog!.sections["task"]!.first { $0.id == section }!.items[0]
        precondition(received.symbol == "book" && received.appearance?.color == "teal")
        try mobile.styleSidebarTopic(received, in: .task, look: .init())
        await exchange(mobile)
        await exchange(reopened)
        precondition(InboxClassificationStore(directory: mac.localDirectory).topics(in: .task).first?.appearance?.isDefault == true)
        print("PASS sidebar appearance on phone → Mac → phone, stale draft, reset and relaunch")

        let unfiled = InboxSmartFilter.taskUnsorted.rawValue
        precondition(!mobile.reorderSidebar(unfiled, in: .task, section: section, before: topic))
        precondition(!restored.moveItem(unfiled, to: section, before: topic, in: .task))
        await exchange(mobile)
        await exchange(reopened)
        let afterMove = InboxClassificationStore(directory: mac.localDirectory)
        precondition(afterMove.sections(in: .task)[1].items.map(\.id) == [unfiled])
        precondition(afterMove.sections(in: .task).first { $0.id == section }?.items.map(\.id) == [topic])
        precondition(!afterMove.includes(task, in: .task, selection: unfiled))
        precondition(afterMove.topics(in: .task).map(\.id) == [topic])
        precondition(!afterMove.deleteItem(unfiled, in: .task))
        // This is the same path as the iPhone Move sheet.
        precondition(phone.moveToTopic(task.id, category: .task, topicID: nil, catalog: mobile.browseCatalog))
        await exchange(mobile)
        await exchange(reopened)
        precondition(restored.includes(task, in: .task, selection: unfiled))
        precondition(phone.moveToTopic(task.id, category: .task, topicID: topic, catalog: mobile.browseCatalog))
        await exchange(mobile)
        await exchange(reopened)
        precondition(restored.topicID(for: task) == topic)

        // An offline phone can republish its original snapshot even after Mac deleted both IDs.
        precondition(restored.deleteItem(topic, in: .task) && restored.deleteSection(section, in: .task))
        try offline.write(to: snapshot, options: .atomic)
        await exchange(reopened)
        await exchange(mobile)
        precondition(!restored.hasItem(topic, in: .task) && restored.topicID(for: task) == nil)
        precondition(restored.includes(task, in: .task, selection: unfiled))
        precondition(restored.counts(for: [task], in: .task)[unfiled] == nil)
        precondition(restored.sections(in: .task).flatMap(\.items).filter { $0.id == unfiled }.count == 1)
        precondition(!restored.sections(in: .task).contains { $0.id == section })
        precondition(mobile.browseCatalog?.containsTopic(topic, in: .task) == false)
        precondition(mobile.browseCatalog?.sections["task"]?.contains { $0.id == section } == false)
        print("PASS mobile section, topic and task in one sync, Mac restart, rename and stale replay after deletion")

        // A board drop and its undo are independent assignment changes. Let
        // the Mac consume each one before the next, as on two open devices.
        let samples = [phone.add("插画笔记", kindOverride: .thought)!,
                       phone.add("插画参考", kindOverride: .article)!,
                       phone.add("画草图", kindOverride: .task)!]
        var destinations: [CaptureCategory: String] = [:]
        for record in samples {
            let category = record.category
            destinations[category] = try mobile.createSidebarTopic("绘画", in: category, sectionID: nil)
        }
        await exchange(mobile)
        await exchange(reopened)
        await exchange(mobile)
        for undo in [false, true] {
            for record in samples {
                let target = destinations[record.category]!
                precondition(phone.moveToTopic(record.id, category: record.category, topicID: undo ? nil : target,
                                               catalog: mobile.browseCatalog))
            }
            await exchange(mobile)
            await exchange(reopened)
            await exchange(mobile)
            let persisted = InboxClassificationStore(directory: mac.localDirectory)
            for record in samples {
                let expected = undo ? nil : destinations[record.category]!
                let desktopRecord = mac.records.first { $0.id == record.id }!
                let phoneRecord = phone.records.first { $0.id == record.id }!
                precondition(desktopRecord.text == record.text && desktopRecord.category == record.category)
                precondition(restored.topicID(for: desktopRecord) == expected)
                precondition(persisted.topicID(for: desktopRecord) == expected)
                precondition(mobile.browseCatalog!.resolvedTopicID(for: phoneRecord) == expected)
            }
        }
        print("PASS phone category moves and undo round-trip to persisted Mac folders for notes, bookmarks and tasks")
    }

    static func checkAIEyes() {
        let idle = AIEyePose()
        precondition(AIEyePose.orbit(0) == idle && AIEyePose.blink(0) == idle)
        precondition(AIEyePose.blink(0.245).openness < 0.2 && AIEyePose.blink(0.43) == idle)
        precondition(AIEyePose.orbit(0.37).gaze.x > 14 && AIEyePose.orbit(1.11).gaze.x < -14)
        for side: CGFloat in [14, 17, 18, 20, 21, 22, 23] {
            let brackets = AIEyeArt.brackets(side).boundingBoxOfPath
            let pupil = AIEyeArt.eyes(side).boundingBoxOfPath
            precondition(brackets.minX > 0 && brackets.maxX < side && pupil.midY < side / 2)
            for sample in 0...90 {
                let pose = AIEyePose.orbit(Double(sample) / 60)
                let eyes = AIEyeArt.eyes(side, pose: pose)
                precondition(eyes.boundingBoxOfPath.minX > side * 0.23 && eyes.boundingBoxOfPath.maxX < side * 0.77)
                precondition(!eyes.contains(CGPoint(x: side / 2, y: side / 2)), "Eyes must stay separated")
            }
            for scheme in [ColorScheme.light, .dark] {
                let render = ImageRenderer(content: AIEyeGlyph(size: side).environment(\.colorScheme, scheme))
                render.scale = 3
                let raster = NSBitmapImageRep(cgImage: render.cgImage!)
                let mid = raster.pixelsWide / 2
                precondition(raster.colorAt(x: mid, y: mid)!.alphaComponent < 0.05)
                for x in [122, 198] {
                    let eye = raster.colorAt(x: (x - 19) * raster.pixelsWide / 282, y: mid)!
                    precondition(eye.alphaComponent > 0.85 && eye.blueComponent > eye.redComponent + 0.25)
                }
            }
        }
        print("PASS AI eye separation, blue pupils, orbit and single blink in both appearances")
    }

    static func checkSettingsIcons() {
        precondition(WorkspaceSetup.Page.allCases.count == 6)
        for page in WorkspaceSetup.Page.allCases {
            for selected in [false, true] {
                let icon = WorkspaceSettingIcon(page: page)
                    .foregroundStyle(selected ? Color.white : Color.black)
                let render = ImageRenderer(content: icon)
                render.scale = 3
                let bitmap = NSBitmapImageRep(cgImage: render.cgImage!)
                precondition(bitmap.pixelsWide == 54 && bitmap.pixelsHigh == 54)
                var bounds = CGRect.null
                for y in 0..<54 {
                    for x in 0..<54 {
                        guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
                        let ink = [color.redComponent, color.greenComponent, color.blueComponent]
                        precondition(ink.allSatisfy { selected ? $0 > 0.95 : $0 < 0.05 }, page.rawValue)
                        bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                precondition(bounds.width > 24 && bounds.height > 24 && bounds.minX > 0 &&
                             bounds.minY > 0 && bounds.maxX < 54 && bounds.maxY < 54, page.rawValue)
            }
        }
        print("PASS seven settings sidebar glyphs inherit row colors without clipping")
    }

    static func checkActionIcons() {
        // Native menus preserve the dimensions of a template. Transparent padding is
        // deliberate: it keeps the same center as a plain button at each optical size.
        for glyph in NevenActionIcon.allCases {
            for side in [16, 18, 20, 22] {
                let image = glyph.template(side)
                precondition(image.isTemplate && image.size == CGSize(width: side, height: side))
                precondition(image === glyph.template(side))
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    preconditionFailure("Missing action image: " + glyph.rawValue)
                }
                let rep = NSBitmapImageRep(cgImage: cg)
                var bounds = CGRect.null
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.15 {
                        bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                precondition(!bounds.isNull && bounds.minX > 0 && bounds.minY > 0 &&
                             bounds.maxX < CGFloat(rep.pixelsWide) && bounds.maxY < CGFloat(rep.pixelsHigh),
                             "Empty or clipped: " + glyph.rawValue)
                if glyph == .add {
                    precondition(abs(bounds.midX - CGFloat(rep.pixelsWide) / 2) <= 0.5)
                    precondition(abs(bounds.midY - CGFloat(rep.pixelsHigh) / 2) <= 0.5)
                    precondition(abs(bounds.width - bounds.height) <= 1)
                }
            }
        }
        print("PASS action icon bounds, template reuse and centered plus at four sizes")
    }

    static func aiConnectionPreview() async throws {
        let detected = AIInstallations(codex: temp, workBuddy: temp, buddyCommand: .init(tool: temp), doubao: temp)
        let view = WorkspaceConnectionSettings(detected: .constant(detected), login: .constant(.installed))
            .frame(width: 534, height: 462)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(.init(x: -15000, y: -15000))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        try writeSnapshot(host, name: "ai-connections")
    }

    static func verifyConversation() async throws {
        AIResponseFixture.verify()
        let mock = WorkspaceAIChat.markdownFixture()
        let panel = WorkspaceAIPanel(chat: mock, scope: .all, scopeTitle: nil, module: .module(.idea),
            sections: [], currentRecord: nil, currentList: .all, noteSelection: nil, selectScope: { _ in },
            expanded: .constant(false), availableHeight: 600, preview: nil, launchPreview: {},
            close: {}, send: { _ in }, apply: {}, previewCleanup: {}, applyCleanup: {}, undoCleanup: {}, openReference: { _ in })
        for dark in [false, true] {
            let host = NSHostingView(rootView: panel.frame(width: 424).padding(14)
                .background(SuishouTheme.paper).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setFrameOrigin(.init(x: -15000, y: -15000))
            window.orderBack(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(250))
            try writeSnapshot(host, name: dark ? "ai-reply-dark" : "ai-reply-light")
            precondition(mock.messages.first?.answer == AIResponseFixture.sample)
        }
        let sessions = ContextConversations()
        let chat = sessions.session("idea")
        let note = Capture(id: UUID(), text: "讨论产品设计", kind: .thought, link: nil, createdAt: Date(),
                           dueDate: nil, completed: false, updatedAt: Date())
        let other = Capture(id: UUID(), text: "不在本次范围内", kind: .task, link: nil, createdAt: Date(),
                            dueDate: nil, completed: false, updatedAt: Date())
        var resolutions = 0
        func page() -> ContextInsightRequest {
            resolutions += 1
            return .init(title: "全部笔记", category: .idea, filter: .ideaAll, records: [note, other])
        }
        chat.draft = "  "
        chat.send(scope: page, catalog: { .init() })
        precondition(resolutions == 0 && chat.pending == nil)
        chat.draft = "没有发送的草稿"
        precondition(sessions.session("task").draft.isEmpty && sessions.session("idea") === chat)
        let query = "有多少条笔记？"
        chat.send(query, scope: page, catalog: { .init() })
        chat.send(query, scope: page, catalog: { .init() })
        for _ in 0..<100 where chat.pending != nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(resolutions == 1 && chat.draft == "没有发送的草稿" && chat.turns.count == 1)
        precondition(chat.turns[0].answer.contains("1 条") && Set(chat.turns[0].revisions.keys) == [note.id])
        let material = ConversationMaterial(page(), catalog: .init(), question: "总结")
        let text = material.prompt("总结", prior: "", local: false)
        precondition(text.contains(note.text) && !text.contains(other.text))
        print("PASS conversation idle, scope isolation, no duplicate submission, local count and draft preservation")
    }

    private static func checkCategoryMoves(_ fixtures: [Capture]) {
        let directory = temp.appendingPathComponent("board-tests")
        let models = InboxClassificationStore(directory: directory)
        for record in fixtures {
            let module = record.category
            let parent = module.rawValue + ".topics"
            let a = models.addTopic("设计", to: parent, in: module)!
            let b = models.addTopic("阅读", to: parent, in: module)!
            let topics = models.sections(in: module).flatMap(\.items)
            let initial = CategoryBoardGroup.groups(category: module, records: fixtures, topics: topics,
                                                    topicID: models.topicID(for:), order: [:])
            precondition(initial.count == 3 && initial.first?.records.map(\.id) == [record.id])
            var stale = CaptureBrowseCatalog(sections: [module.rawValue: models.sections(in: module)],
                                             memberships: [module.rawValue: [record.id.uuidString: "removed"]])
            precondition(stale.resolvedTopicID(for: record) == nil)
            stale.memberships[module.rawValue]?[record.id.uuidString] = a
            precondition(stale.resolvedTopicID(for: record) == a)
            precondition(models.moveOnBoard(record, from: nil, to: a))
            precondition(models.moveOnBoard(record, from: a, to: b))
            precondition(!models.moveOnBoard(record, from: a, to: nil), "Stale undo overwrote a newer move")
            precondition(!models.moveOnBoard(record, from: b, to: InboxSmartFilter.initial(for: module).rawValue))
            precondition(InboxClassificationStore(directory: directory).topicID(for: record) == b)
            precondition(models.moveOnBoard(record, from: b, to: a))
            precondition(models.moveOnBoard(record, from: a, to: nil))
            precondition(InboxClassificationStore(directory: directory).topicID(for: record) == nil)
        }
        print("PASS category board moves, reload, undo and stale change protection for all three modules")
    }

    private static func inspectFirstCapture(clipboard: ClipboardStore) async throws {
        resetLayout()
        UserDefaults.standard.removeObject(forKey: FirstCaptureGuide.finishedKey)
        defer { UserDefaults.standard.removeObject(forKey: FirstCaptureGuide.finishedKey) }
        try await prepareDrop("onboarding")
        let root = temp.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = CaptureStore(fileURL: root.appendingPathComponent("records.json"))
        let models = InboxClassificationStore(directory: root)
        let session = InboxDetailSession()
        let quick = QuickCaptureController(store: store, classifications: models)
        let view = InboxView(store: store, quickCapture: quick, classifications: models,
                             audioTranscription: AutomaticAudioTranscription(store: store, detailSession: session),
                             detailSession: session, clipboardStore: clipboard, openClipboardHistory: {},
                             weekRequest: .constant(nil), inboxRequest: .constant(nil), module: CaptureCategory.task.rawValue)
        let host = NSHostingView(rootView: view)
        let frame = NSRect(x: -15000, y: -15000, width: 1050, height: 620)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setContentSize(frame.size)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(650))
        precondition(store.records.isEmpty)
        try writeSnapshot(host, name: "welcome")
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: frame.height - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!)
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        try await click(815, 251)
        for _ in 0..<60 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(30)) }
        try writeSnapshot(host, name: "welcome-editor")
        guard let editor = window.firstResponder as? NSTextView, editor.delegate is CaptureTextEditor.Coordinator else {
            print("FAIL welcome editor")
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        editor.insertText("和设计师确认了新版上线时间", replacementRange: editor.selectedRange())
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try await Task.sleep(for: .milliseconds(550))
        try writeSnapshot(host, name: "welcome-saved")
        precondition(store.records.count == 1 && store.records.first?.category == .idea)
        precondition(UserDefaults.standard.bool(forKey: FirstCaptureGuide.finishedKey))
        try await click(36, 105)
        for _ in 0..<80 where state != "task" { try await Task.sleep(for: .milliseconds(50)) }
        precondition(state == "task")
        try await Task.sleep(for: .milliseconds(350))
        try await click(618, 34)
        for _ in 0..<60 where state != "search" { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300))
        try writeSnapshot(host, name: "welcome-search")
        guard state == "search", let field = window.firstResponder as? NSTextView, field.isFieldEditor else {
            print("FAIL task magnifier focus", state)
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        field.insertText("新版上线", replacementRange: field.selectedRange())
        try await Task.sleep(for: .milliseconds(450))
        try writeSnapshot(host, name: "welcome-found")
        precondition(field.string == "新版上线" && store.records.count == 1)
        print("PASS first note from blank workspace and search from tasks")
    }

    static let settingsSuite = "org.suishouji.fixture.settings." + UUID().uuidString
    static let settingsPrefs = UserDefaults(suiteName: settingsSuite)!
    static let settingsRoot = temp.appendingPathComponent("settings")
    static let settingsDocuments = JournalDocumentStore(directory: settingsRoot)
    static let settingsSchedule = WeChatJournalSchedule(defaults: settingsPrefs, store: WeChatJournalStore(directory: settingsRoot))

    static func inspectSettings() async throws {
        // The preview must follow the actual chord, including two- and five-key shortcuts.
        for action in NativeShortcutAction.allCases {
            let still = ShortcutFrame.still(action)
            precondition(still.resting && still.elapsed < still.duration)
            for count in 2...5 {
                func depths(_ elapsed: Double) -> [Double] {
                    let frame = ShortcutFrame(action: action, elapsed: elapsed)
                    return (0..<count).map { frame.depth(at: $0, count: count) }
                }
                precondition(depths(0).allSatisfy { $0 == 0 })
                let leading = depths(still.trigger - 0.07)
                precondition(leading.first! > leading.last!)
                precondition(depths(still.trigger).allSatisfy { $0 == 1 })
                precondition(depths(still.elapsed).allSatisfy { $0 == 0 })
            }
        }
        let prefs = settingsPrefs
        defer { prefs.removePersistentDomain(forName: settingsSuite) }
        try FileManager.default.createDirectory(at: settingsRoot, withIntermediateDirectories: true)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: prefs)
        precondition(WorkspaceSetup.selection(prefs.string(forKey: WorkspaceSetup.selectionKey)) == .capture)
        let store = CaptureStore(fileURL: settingsRoot.appendingPathComponent("blank.json"))
        let models = InboxClassificationStore(directory: settingsRoot)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardStore(storageURL: settingsRoot.appendingPathComponent("clipboard.json"),
                                       pasteboard: board, sourceApplication: { nil })
        let sync = CaptureFolderSync(store: store, preferences: prefs)
        precondition(sync.settingsStatus.title == "仅本机")
        var transfer = CaptureTransfer()
        func status() -> SettingStatus {
            CaptureFolderSync.describe(.finished(.now), transfer: transfer, configured: true, peer: "iPhone")
        }
        precondition(status().title == "等待 iPhone 连接")
        transfer.readCounterpart = true
        precondition(status().tone != .ok)
        transfer.receivedReply = true
        precondition(status().tone == .ok)
        transfer.phase = .uploadError
        precondition(status().tone == .failure)
        let view = WorkspaceSettings(sync: sync,
                                     quick: QuickCaptureController(store: store, classifications: models),
                                     clipboard: ClipboardShelfController(store: clipboard, inbox: store, attachmentDirectory: settingsRoot),
                                     selection: SelectionCapture { _ in false }, followsSystemAppearance: .constant(true))
        let host = NSHostingView(rootView: view.defaultAppStorage(prefs)
            .background(Color(nsColor: .windowBackgroundColor)))
        let rect = NSRect(x: -15000, y: -15000, width: 762, height: 574)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(480))
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = table(in: child) { return table }
            }
            return nil
        }
        guard let sidebar = table(in: host), sidebar.selectedRow >= 0 else {
            print("FAIL missing settings sidebar selection")
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let groups = WorkspaceSetup.Group.allCases
        let pages = groups.flatMap { $0.pages }
        // The native sidebar includes one heading before the items of each group.
        var cursor = 0
        var rows = [Int]()
        for group in groups {
            cursor += 1
            for _ in group.pages { rows.append(cursor); cursor += 1 }
        }
        precondition(sidebar.numberOfRows == cursor && sidebar.selectedRow == rows.first)
        for (row, page) in zip(rows, pages) {
            if page != .capture {
                sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            try await Task.sleep(for: .milliseconds(300))
            try writeSnapshot(host, name: "settings-" + page.rawValue)
            if page == .capture {
                window.appearance = NSAppearance(named: .darkAqua)
                try await Task.sleep(for: .milliseconds(180))
                try writeSnapshot(host, name: "settings-capture-dark")
                window.appearance = NSAppearance(named: .aqua)
            }
            guard WorkspaceSetup.selection(prefs.string(forKey: WorkspaceSetup.selectionKey)) == page else {
                print("FAIL settings navigation", page, sidebar.selectedRow)
                throw CocoaError(.validationMissingMandatoryProperty)
            }
        }
        WorkspaceSetup.openJournal(in: prefs)
        try await Task.sleep(for: .milliseconds(250))
        precondition(sidebar.selectedRow == rows[pages.firstIndex(of: .schedule)!])
        let selected = sidebar.selectedRow
        let reopened = NSHostingView(rootView: view.defaultAppStorage(prefs))
        window.contentView = reopened
        try await Task.sleep(for: .milliseconds(400))
        precondition(table(in: reopened)?.selectedRow == selected)
        precondition(!settingsSchedule.enabled && store.records.isEmpty)
        print("PASS empty settings, six pages, disabled schedule and two-way sync verification")
    }

    static func verifyRecall() async throws {
        let date = Date()
        let note = Capture(id: UUID(), text: "花市计划", kind: .thought, link: nil, createdAt: date,
                           dueDate: nil, completed: false, updatedAt: date)
        let todo = Capture(id: UUID(), text: "花市买玫瑰", kind: .task, link: nil, createdAt: date,
                           dueDate: date, completed: false, updatedAt: date)
        let link = Capture(id: UUID(), text: "花市攻略", kind: .article, link: URL(string: "https://example.org"),
                           createdAt: date, dueDate: nil, completed: false, updatedAt: date)
        let key = RecallSearch.day(date)
        let entry = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: key, section: "生活", minute: 900, sentence: "去花市")
        let data = RecallCorpus(records: [note, todo, link], catalog: .init(diary: [key: [entry.line]]), pending: [entry])
        let sources = data.sources()
        precondition(Set(sources.map(\.kind)).count == 4 && sources.count == 4)
        precondition(sources.allSatisfy(data.stillContains))
        let chat = RecallConversation()
        var calls = [String]()
        chat.ask("还有几项任务没完成", service: .device, scope: .all, corpus: { data }) { calls.append($0 ?? "error") }
        chat.cancel()
        chat.ask("有多少条记录", service: .device, scope: .all, corpus: { data }) { calls.append($0 ?? "error") }
        for _ in 0..<200 where chat.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
        precondition(calls.count == 1 && calls[0].contains("4 条") && chat.turns.count == 1)
        chat.ask("有多少条记录", service: .device, scope: .kind(.diary), corpus: { data }) { calls.append($0 ?? "error") }
        for _ in 0..<200 where chat.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
        precondition(calls.count == 2 && calls[1].contains("1 条"))
        let earlier = Calendar.current.date(byAdding: .day, value: -2, to: date)!
        let later = Calendar.current.date(byAdding: .day, value: 1, to: date)!
        func task(_ title: String, _ deadline: Date?, _ created: Date, done: Bool = false) -> Capture {
            Capture(id: UUID(), text: title, kind: .task, link: nil, createdAt: created,
                    dueDate: deadline, completed: done, updatedAt: date)
        }
        let tasks = [todo, task("浇花", nil, earlier), task("拿快递", nil, date), task("还书", earlier, earlier),
                     task("出门", later, date), task("已办理", earlier, earlier, done: true)]
        let sample = RecallCorpus(records: tasks + [note, link], catalog: data.catalog, pending: [],
                                  focus: .init(title: "任务", ids: Set(tasks.map(\.id)), selectedID: todo.id))
        let ranges = InboxSmartFilter.DateRanges(now: date, calendar: .current)
        let rows = sample.sources(now: date)
        let checks: [(InboxSmartFilter, String)] = [
            (.taskAll, "还有几项任务没完成？"), (.taskUndated, "无日期任务有几项？"),
            (.taskOverdue, "逾期任务有多少项？"), (.taskToday, "今天还有几项任务没完成？"),
            (.taskTomorrow, "明天有几项待办？"), (.taskNextSeven, "未来 7 天有几项任务？"),
            (.taskCompleted, "已完成的任务有多少项？")
        ]
        for (filter, query) in checks {
            let expected = Set(tasks.filter { filter.matches($0, hasTopic: false, dates: ranges) }.map(\.id))
            let found = RecallSearch(query, sources: rows, previous: [], now: date)
            precondition(Set(found.evidence.map(\.id)) == expected && found.total == expected.count, query)
        }
        let dialogue = RecallConversation()
        func ask(_ question: String, _ count: Int, scope: RecallScope = .all) async throws {
            let before = dialogue.turns.count
            dialogue.ask(question, service: .device, scope: scope, corpus: { sample }) { _ in }
            for _ in 0..<200 where dialogue.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
            precondition(dialogue.turns.count == before + 1 && dialogue.turns.last!.answer.contains("\(count) 条"), question)
        }
        try await ask("还有几项任务没完成？", 5)
        try await ask("其中有几项没有日期？", 2)
        try await ask("那有日期的呢？", 3)
        try await ask("明天呢？", 1)
        try await ask("那后天呢？", 0)
        try await ask("那今天呢？", 2)
        try await ask("今天有几条日记？", 1, scope: .kind(.diary))
        try await ask("那明天呢？", 1)
        try await ask("「花市」相关的笔记和收藏有几条？", 2)
        try await ask("其中有几条？", 1, scope: .kind(.bookmark))
        dialogue.ask("明天有几项任务？", service: .device, scope: .all, corpus: { sample }) { _ in preconditionFailure("已打断") }
        dialogue.interrupt()
        try await ask("不对，我问的是今天", 2)
        precondition(dialogue.turns.count == 11)
        precondition(sample.sources(scope: .page).count == tasks.count)
        precondition(sample.sources(scope: .selection).map(\.id) == [todo.id])
        try await ask("这里有多少条记录？", tasks.count, scope: .page)
        try await ask("有多少条记录？", 1, scope: .selection)
        try await ask("全部记录有多少条？", tasks.count + 3)
        print("PASS current list, selected record, return to all without leaking prior answers")
        print("PASS seven list filters, continuous follow-ups, scope switching, corrections while thinking")
        for dark in [false, true] {
            let panel = RecallPanel(launch: .init(voice: false), corpus: { data }, open: { _ in }, close: {}, pageTools: {})
            let host = NSHostingView(rootView: panel.frame(width: 520, height: 570).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setFrameOrigin(.init(x: -15000, y: -15000))
            window.orderBack(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(250))
            try writeSnapshot(host, name: dark ? "recall-dark" : "recall-light")
        }
        print("PASS four sources, pending diary dedup, cancelled questions, local counts, scope and conversation snapshots")
    }

    static func lunarSnapshots() async throws {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 17, minute: 30))!
        let birthday = LunarAnniversary.from(date)
        let rule = TaskRecurrence(lunar: birthday)
        precondition(rule.displayLabel(anchor: date) == "农历每年（冬月初二）")
        let schedule = TaskSchedule(date: date, precision: .time, recurrence: rule, reminderMinutes: 0)
        var applied: TaskSchedule?
        func show<V: View>(_ view: V, name: String, dark: Bool) async throws {
            let host = NSHostingView(rootView: view.fixedSize())
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -15000, y: -15000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(220))
            try writeSnapshot(host, name: name + (dark ? "-dark" : "-light"))
            precondition(size.width == 280 && size.height < 650)
            if name == "birthday" && !dark {
                func click(_ x: CGFloat, _ y: CGFloat) async throws {
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        window.sendEvent(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: host.bounds.height - y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!)
                        try await Task.sleep(for: .milliseconds(80))
                    }
                    window.setContentSize(host.fittingSize)
                    try await Task.sleep(for: .milliseconds(150))
                }
                try await click(220, 27)
                try await click(231, 162) // 腊月
                try await click(139, 236) // 初三
                try writeSnapshot(host, name: "birthday-selection")
                try await click(141, host.bounds.height - 30)
                try writeSnapshot(host, name: "birthday-preview")
                precondition(applied == nil)
                try await click(203, host.bounds.height - 30)
                let chosen = LunarAnniversary(month: 12, day: 3)
                precondition(applied?.recurrence?.lunar == chosen && applied?.reminderMinutes == 0)
                precondition(applied?.date.map { Calendar.current.component(.hour, from: $0) } == 17)
                precondition(applied?.date.map { Calendar.current.startOfDay(for: $0) } == chosen.next(onOrAfter: Date()))
            }
        }
        for dark in [false, true] {
            try await show(TaskDatePicker(schedule: schedule) { applied = $0 }, name: "birthday", dark: dark)
            try await show(LunarBirthdayPicker(initial: birthday, back: {}, choose: { _, _ in })
                .padding(15).frame(width: 280).background(SuishouTheme.paper), name: "lunar", dark: dark)
            try await show(TaskRecurrenceOptions(selected: rule, startDay: date, anchor: date,
                choose: { _ in }, onCustom: {}, onBack: {}).padding(15).frame(width: 280)
                .background(SuishouTheme.paper), name: "repeat", dark: dark)
        }
        print("PASS lunar picker and annual rule in light and dark mode")
    }

    static func snapshot() async throws {
        if ProcessInfo.processInfo.environment["LUNAR_ONLY"] == "1" {
            try await lunarSnapshots()
            return
        }
        if ProcessInfo.processInfo.environment["RECALL_ONLY"] == "1" {
            try await verifyRecall()
            try await verifyConversation()
            return
        }
        try await convertedImageDetails()
        if ProcessInfo.processInfo.environment["ATTACHMENT_ONLY"] == "1" {
            try imageCopy()
            return
        }
        try await selectionDrafts()
        if ProcessInfo.processInfo.environment["SELECTION_ONLY"] == "1" { return }
        try await inspectSettings()
        if ProcessInfo.processInfo.environment["SETTINGS_ONLY"] == "1" { return }
        try await verifyRecall()
        try await verifyConversation()
        try await aiConnectionPreview()
        checkSettingsIcons()
        checkActionIcons()
        checkAIEyes()
        try await mobileSidebar()
        try await codexHandoff()
        calendarFilters()
        try await inspectBrowsePanel()
        try await inlineDrafts()
        checkBrandMark()
        try imageCopy()
        let store = CaptureStore(fileURL: temp.appendingPathComponent("captures.json"))
        let models = InboxClassificationStore(directory: temp)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardStore(storageURL: temp.appendingPathComponent("clipboard.json"), pasteboard: board, sourceApplication: { nil })
        try await inspectFirstCapture(clipboard: clipboard)
        try intake(clipboard, board: board)
        await clipboardNote()
        try await WorkspaceAIChat.verifyActions(in: temp.appendingPathComponent("assistant"), clipboard: clipboard)
        let detail = InboxDetailSession()
        let quick = QuickCaptureController(store: store, classifications: models)
        let audio = AutomaticAudioTranscription(store: store, detailSession: detail)
        let titles = ["整理工作台的图标与字号", "给窗台上的迷迭香浇水", "预约下一次复盘，检查移动端与电脑之间的同步是否及时", "确认新版本的发布计划", "订周末的车票", "阅读设计周报"]
        let files = ["布局说明.md", "字号检查.txt"].map { temp.appendingPathComponent($0) }
        for file in files { try file.lastPathComponent.write(to: file, atomically: true, encoding: .utf8) }
        for (i, title) in titles.enumerated().reversed() {
            let due = Calendar.current.date(byAdding: .day, value: [-2,0,1,12,3,30][i], to: Date())!
            let body = i == 0 ? "核对布局、间距和颜色。\n\n- 任务列表\n- 详情页" : i == 3 ? "周三前完成第一轮验收。" : ""
            let saved = store.add(title, kindOverride: .task, attachment: i == 0 ? .files(files) : nil,
                                  fallbackDueDate: due, formattedBody: (title,body))!
            if i < 3 { models.addTopic(["👨🏻‍💻 工作","🌱 生活","阅读计划"][i], to: "task.topics", in: .task, assigning: saved) }
        }
        // Exercise the same reschedule mutation as a click in a list and a change in the inspector.
        var sample = store.records.first { $0.category == .task }!
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        sample.dueDate = calendar.date(byAdding: .minute, value: 935, to: start)!
        sample.dueDateIsManual = true
        sample.manualPrecision = .time
        let rule = TaskRecurrence(frequency: .monthly)
        sample.taskRecurrence = rule
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        sample.applyWorkspaceSchedule(tomorrow, recurrence: rule)
        precondition(sample.dueDate == calendar.date(byAdding: .minute, value: 935, to: tomorrow))
        precondition(sample.taskRecurrence == rule && sample.taskRecurrenceAnchor == start)
        sample.applyWorkspaceSchedule(nil, recurrence: nil)
        precondition(sample.dueDate == nil && sample.taskRecurrence == nil && sample.taskRecurrenceAnchor == nil)
        print("PASS reschedule keeps time and cadence, clear removes recurrence")
        let firstNote = store.add("随想", kindOverride: .thought, formattedBody: ("随想", "春日出行计划"))!
        let dragRecord = store.records.first { $0.taskMarkdown?.contains("核对布局") == true }!
        defer { UserDefaults(suiteName: dragSuite)?.removePersistentDomain(forName: dragSuite) }
        try await prepareDrop(models.topicID(for: dragRecord)!)
        try await inspectFiling(.ideaUnsorted, clipboard: clipboard)
        try await inspectFiling(.taskUnsorted, clipboard: clipboard)
        try await inspectFiling(.collectionUnsorted, clipboard: clipboard)
        let note = store.add("花市记录", kindOverride: .inbox,
                             formattedBody: ("花市记录", "浇水与日照"), quickMemoText: "花市记录\n浇水与日照\n\n- 兰花\n- 迷迭香")!
        let bookmark = store.add("周末阅读", kindOverride: .article,
                                 formattedBody: ("周末阅读", "手绘地图上的城市故事"))!
        checkCategoryMoves([note, dragRecord, bookmark])
        let journal = JournalDocumentStore(directory: temp)
        func dueOffset(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: .now)! }
        let firstDay = DiaryBrowser.key(dueOffset(1))
        let phoneID = UUID()
        for _ in 0..<2 {
            precondition(journal.acceptMobileEntry(phoneID, day: firstDay, section: "生活", minute: 1160, text: "晚饭后沿着河边散步。"))
        }
        precondition(journal.days[firstDay]?.items.count == 1)
        journal.edit(firstDay) { $0.items.removeAll() }
        let reloaded = JournalDocumentStore(directory: temp)
        precondition(reloaded.acceptMobileEntry(phoneID, day: firstDay, section: "生活", minute: 1160, text: "晚饭后沿着河边散步。"))
        precondition(reloaded.days[firstDay]?.items.isEmpty == true)
        precondition(reloaded.recordRun(day: DiaryBrowser.key(dueOffset(2)), wechat: false, feishu: true, latest: dueOffset(3)))
        precondition(DiaryBrowser.grid(DiaryBrowser.date("2024-02-09")!).compactMap { $0 }.count == 29)
        precondition(DiaryBrowser.grid(DiaryBrowser.date("2026-03-10")!).count == 42)
        precondition(DiaryBrowser.date("2026-02-29") == nil)
        precondition(DiaryBrowser.matches(["会议", "飞书", "09"], day: "2026-12-13", sentence: "复盘会议",
                                          time: "09:30", section: "工作", sources: ["飞书"]))
        precondition(!DiaryBrowser.matches(["会议", "微信"], day: "2026-12-13", sentence: "复盘会议",
                                           time: "09:30", section: "工作", sources: ["飞书"]))
        let leap = calendar.date(from: .init(year: 2024, month: 1, day: 31))!
        let february = TaskCalendarPeriod.month.step(1, from: leap)
        precondition(calendar.component(.day, from: february) == 29)
        precondition(TaskCalendarPeriod.week.step(-1, from: TaskCalendarPeriod.week.step(1, from: leap)) == leap)
        print("PASS diary combined search and calendar boundaries")
        precondition(DiaryBrowser.timeRank("09:30") < DiaryBrowser.timeRank("下午"))
        precondition(DiaryBrowser.timeRank("下午") < DiaryBrowser.timeRank("19:20"))
        precondition(DiaryBrowser.timeRank(nil) > DiaryBrowser.timeRank("23:59"))
        let summary = DiaryDigest.extract(["讨论了下一版日历的交互。保留了当天的视图。", "商定下周上线。"])
        precondition(!summary.isEmpty && summary.filter { $0 == "。" }.count == 1)
        precondition(DiaryDigest.extract(["整理项目进展。","整理项目进展。"]) == "整理项目进展。")
        print("PASS diary digest, timeline order, calendar boundaries and phone contribution idempotence after deletion")
        reloaded.edit(DiaryBrowser.key(.now)) { page in
            page.items = [
                JournalItem(section: .work, text: "日历安排「产品体验评审」",
                            evidence: [.init(source: .init(rawValue: "飞书日历"), title: "", text: "日历安排「产品体验评审」", links: [])],
                            minuteOfDay: min(1439, DiaryActivity.minute(.now) + 35)),
                JournalItem(section: .life, text: "日历安排「去河边散步」",
                            evidence: [.init(source: .init(rawValue: "苹果日历"), title: "", text: "日历安排「去河边散步」", links: [])],
                            minuteOfDay: min(1439, DiaryActivity.minute(.now) + 90)),
                JournalItem(section: .work, text: "日历安排「项目复盘」",
                            evidence: [.init(source: .init(rawValue: "飞书日历"), title: "", text: "日历安排「项目复盘」", links: [])],
                            minuteOfDay: max(0, DiaryActivity.minute(.now) - 55)),
                JournalItem(section: .life, text: "窗台的薄荷终于发芽了。", minuteOfDay: 0),
                JournalItem(section: .life, text: "收藏「窗台的薄荷养护指南」",
                            evidence: [.init(source: .init(rawValue: "收藏"), title: "", text: "收藏「窗台的薄荷养护指南」", links: [])], minuteOfDay: 2),
                JournalItem(section: .life, text: "收藏「截图 · 2026年12月30日 17:39」",
                            evidence: [.init(source: .init(rawValue: "收藏"), title: "", text: "收藏「截图 · 2026年12月30日 17:39」", links: [])], minuteOfDay: 3),
                JournalItem(section: .work, text: "明天先不说按钮在哪儿，看看大家能不能自己找到原话。", minuteOfDay: DiaryActivity.minute(.now))
            ]
        }
        let chatDay = DiaryBrowser.key(.now)
        let chatTime = DiaryDayIndex.clock(max(0, DiaryActivity.minute(.now) - 5))
        let chat = WeChatJournalEntry(day: chatDay, text: "【生活】\(chatTime)｜散步｜和朋友约好周末沿河散步。", updatedAt: .now)
        reloaded.importWeChat([chat, chat])
        precondition(reloaded.days[chatDay]?.pending.isEmpty == true)
        precondition(reloaded.days[chatDay]?.timelineItems.filter { $0.text == "和朋友约好周末沿河散步。" }.count == 1)
        for (n, sentence) in [(1,"和团队敲定了下周的发布计划。"), (2,"修改了阅读清单的分组方式。"),
                              (4,"整理了本周的客户访谈记录。"), (11,"讨论了手表录音的交互细节。"), (44,"确定了秋季出行路线。")] {
            reloaded.edit(DiaryBrowser.key(dueOffset(n))) { page in
                page.items = [
                    JournalItem(section: .life, text: "晚饭后沿着河边散步。", minuteOfDay: 1160),
                    JournalItem(section: .work, text: sentence, evidence: [.init(source: .feishu, title: "", text: sentence, links: [])], minuteOfDay: 570),
                    JournalItem(section: .work, text: "收到试用反馈，确认两个需要调整的细节。", evidence: [.init(source: .wechat, title: "", text: "收到试用反馈。", links: [])], timePeriod: .afternoon)
                ]
                if n == 1 {
                    page.items += [
                        JournalItem(section: .life, text: "清晨沿湖走了一圈。", minuteOfDay: 462),
                        JournalItem(section: .work, text: "试了两版，下午约了朋友聊聊。", minuteOfDay: 866),
                        JournalItem(section: .life, text: "落日映在江面上。", minuteOfDay: 1038),
                        JournalItem(section: .life, text: "桥上的灯亮了。", minuteOfDay: 1122),
                        JournalItem(section: .life, text: "读完了这本书的最后一章。", minuteOfDay: 1356)
                    ]
                }
            }
        }
        let cases: [(String, Int, Bool, Capture?)] = [
            ("light",1050,false,nil),("codex",1050,false,nil),("dark",1050,true,nil),("narrow",630,false,nil),
            ("compact-detail",720,false,nil),("notes",1000,true,note),
            ("notes-narrow",490,false,firstNote),("collection",1000,false,bookmark),
            ("cards",1050,false,note),("gallery",1050,true,bookmark),("week",1050,false,nil),("month",1050,false,nil),
            ("category-tasks",1100,false,nil),("category-compact",510,true,nil),
            ("category-notes",980,false,note),("category-collections",990,true,bookmark),
            ("today",1016,true,nil),("undated",1016,true,nil),("minimum",490,false,nil),("completion-undo",1016,false,nil),("journal",980,true,nil),("journal-light",1100,false,nil),("journal-compact",510,false,nil),("journal-calendar",980,false,nil)
        ]
        let diaryOnly = ProcessInfo.processInfo.environment["DIARY_SNAPSHOTS_ONLY"] == "1"
        for (name,width,dark,record) in cases where !diaryOnly || name.hasPrefix("journal") {
            resetLayout()
            if name == "cards" { UserDefaults.standard.set(true, forKey: "browse.notes.cards") }
            if name == "gallery" { UserDefaults.standard.set(true, forKey: "browse.collection.gallery") }
            if name == "category-notes" { UserDefaults.standard.set(true, forKey: "browse.notes.categories") }
            if name == "category-collections" { UserDefaults.standard.set(true, forKey: "browse.collection.categories") }
            if name == "category-tasks" || name == "category-compact" {
                UserDefaults.standard.set("categories", forKey: "browse.tasks.view")
            }
            if name == "week" || name == "month" {
                UserDefaults.standard.set("calendar", forKey: "browse.tasks.view")
                UserDefaults.standard.set(name == "week" ? TaskCalendarPeriod.week.rawValue : TaskCalendarPeriod.month.rawValue,
                                          forKey: "browse.tasks.period")
            }
            if name.hasPrefix("journal") { UserDefaults.standard.set(name != "journal-calendar", forKey: "snapshot.diarySidebar") }
            let frame = NSRect(x: 0, y: 0, width: width, height: name == "minimum" ? 460 : 620)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = InboxView(store: store, quickCapture: quick, classifications: models,
                                 audioTranscription: audio, detailSession: detail, clipboardStore: clipboard,
                                 openClipboardHistory: {}, weekRequest: .constant(nil),
                                 inboxRequest: .constant(name.hasPrefix("category-") ? nil : record.map { InboxNavigationRequest(target: .record($0.id)) }),
                                 folderSync: name == "codex" ? CaptureFolderSync(store: store, preferences: UserDefaults(suiteName: dragSuite)!) : nil,
                                 onDockModuleChange: { dockModule = $0 },
                                 module: name.hasPrefix("journal") ? "journal" : (record?.category ?? .task).rawValue,
                                 selections: name == "today" ? [.task: InboxSmartFilter.taskToday.rawValue] :
                                    (name == "undated" ? [.task: InboxSmartFilter.taskUndated.rawValue] : [:]))
            let dropRows = DropRows()
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
                .onPreferenceChange(CodexDropRows.self) { dropRows.frames = $0 })
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(frame.size)
            window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(name == "light" ? 1800 : 580))
            if name == "completion-undo" {
                let ids = store.records.filter { $0.kind == .task && !$0.completed && $0.taskRecurrence == nil }
                    .sorted { $0.text.count < $1.text.count }.suffix(2).map(\.id)
                precondition(ids.count == 2)
                for id in ids { store.toggleCompleted(id, offerUndo: true) }
                try await Task.sleep(for: .milliseconds(340))
                try writeSnapshot(host, name: name)
                for id in ids.reversed() {
                    precondition(store.undoCompletion?.taskID == id && store.undoLastChange())
                }
                precondition(store.undoCompletion == nil)
                print("PASS task list completion feedback and consecutive Cmd-Z actions")
            } else {
                try writeSnapshot(host, name: name)
            }
            if name == "codex" { try await inspectDrop(window, store: store, models: models, rows: dropRows) }
            if name == "journal" {
                func findTimeline(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView, scroll.bounds.width > 320,
                       (scroll.documentView?.bounds.height ?? 0) > scroll.bounds.height + 400 { return scroll }
                    for child in view.subviews {
                        if let timeline = findTimeline(child) { return timeline }
                    }
                    return nil
                }
                guard let timeline = findTimeline(host) else { preconditionFailure("Missing Mac diary timeline") }
                for (label, y) in [("overnight", 510), ("dusk", 1010), ("morning", 795), ("return", 0)] {
                    timeline.contentView.scroll(to: .init(x: 0, y: CGFloat(y)))
                    timeline.reflectScrolledClipView(timeline.contentView)
                    try await Task.sleep(for: .milliseconds(300))
                    try writeSnapshot(host, name: "journal-" + label)
                }
            }
            if name == "journal-calendar" {
                // Exercise the real split reader, then open the month from
                // its date. All events stay in this off-screen test window.
                let mouse = dragEvents(in: window)
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x, y: frame.height - y)
                }
                try await mouse(.leftMouseDown, point(128, 210))
                try await mouse(.leftMouseDragged, point(270, 210))
                try await mouse(.leftMouseDragged, point(285, 155))
                try await mouse(.leftMouseUp, point(285, 155))
                try await Task.sleep(for: .milliseconds(260))
                try writeSnapshot(host, name: "journal-dial")
                try await mouse(.leftMouseDown, point(163, 28))
                try await mouse(.leftMouseUp, point(163, 28))
                try await Task.sleep(for: .milliseconds(300))
                try writeSnapshot(host, name: "journal-month")
            }
            try await inspectInline(name, window: window, store: store, global: quick, journalDay: DiaryBrowser.key(.now))
            if name == "light" {
                try await rapidTaskSwitch(window, store: store, session: detail)
                try await inspect(window)
            }
            window.close()
        }
        if diaryOnly {
            let day = DiaryJourney(lines: [
                .init(id: UUID(), time: "07:42", section: "生活", sentence: "清晨沿湖走了一圈。",
                      sources: ["手表录音"], supplemental: false),
                .init(id: UUID(), time: "17:18", section: "生活", sentence: "落日映在江面上。回去时，桥上的灯亮了。",
                      sources: ["笔记"], supplemental: false)
            ], foldChats: false)
            let index = DiaryDayIndex(day, story: DiaryStory(day, independent: true), photos: [])
            for (key, width, height) in [("dawn", 760.0, 580.0), ("sunset", 490.0, 450.0)] {
                let reel = DiaryReel(index, until: 1439, start: key == "dawn" ? index.points.first?.id : index.points.last?.id)
                let content = DiaryReplay(title: "昨天   2026 年 12 月 31 日", reel: reel, hasPrevious: true,
                                          earlier: {}, close: { _ in })
                let host = NSHostingView(rootView: content.environment(\.scenePhase, .active))
                let window = NSWindow(contentRect: .init(x: -15000, y: -15000, width: width, height: height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.setContentSize(.init(width: width, height: height))
                window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(450))
                try writeSnapshot(host, name: "journal-replay-" + key)
                window.orderOut(nil)
            }
        }
        if diaryOnly { return }
        let raw = "明天下午三点 和客户讨论产品方案"
        quick.prepareDraft(category: .task, date: nil)
        quick.draft = raw
        precondition(quick.visibleDeadline != nil && !quick.destinations.isEmpty)
        let topic = quick.destinations[0]
        quick.destinationID = topic.id
        let preview = NSHostingView(rootView: QuickCaptureView(controller: quick))
        let frame = NSRect(x: -15000, y: -15000, width: 514, height: 248)
        let popup = NSPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        popup.isReleasedWhenClosed = false
        popup.contentView = preview
        popup.setContentSize(frame.size)
        popup.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        try writeSnapshot(preview, name: "task-entry")
        let saved = quick.saveDraft()!
        precondition(saved.taskDisplayTitle == "和客户讨论产品方案" && models.topicID(for: saved) == topic.id)
        quick.prepareDraft(category: .idea, date: nil)
        quick.draft = "任务：明天整理资料\n\n- 访谈"
        precondition(quick.visibleDeadline == nil)
        try await Task.sleep(for: .milliseconds(350))
        try writeSnapshot(preview, name: "note-entry")
        let plain = quick.saveDraft()!
        precondition(plain.category == .idea && plain.dueDate == nil && plain.unifiedNoteText.hasPrefix("任务：明天"))
        quick.prepareDraft(category: .collection, date: nil)
        quick.draft = raw
        precondition(quick.visibleDeadline == nil && quick.saveDraft()?.category == .collection)
        popup.close()
        print("PASS quick capture type, task date, topic and literal Markdown note")
    }
}
