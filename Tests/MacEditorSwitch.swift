import SwiftUI
import WebKit

// Only the unrelated journal link and attachment preview UI are stubbed.
typealias QuickCaptureMarkdown = CaptureMarkdown
enum JournalInput {
    static func validDay(_: String) -> Bool { false }
}
extension Notification.Name {
    static let openJournalDay = Notification.Name("test.openJournalDay")
}
struct AttachmentPreview: View {
    let attachment: CaptureAttachment
    var mediaBounds: CGSize?
    let onRemove: (Int) -> Void
    var body: some View { Color.gray.frame(width: mediaBounds?.width, height: mediaBounds?.height) }
}

@MainActor
private final class Navigation: ObservableObject {
    let session = InboxDetailSession()
    @Published var selected: UUID
    var visited: [UUID] = []

    init(selected: UUID) { self.selected = selected }

    func jump(_ id: UUID) {
        session.navigate(module: "idea", selection: id.uuidString) {
            self.visited.append(id)
            self.selected = id
        }
    }
}

private struct Detail: View {
    @ObservedObject var navigation: Navigation
    let store: CaptureStore

    var body: some View {
        MacMemoEditor(id: navigation.selected, initialDate: .now, store: store,
                      convert: { _ in }, close: {})
            .environmentObject(navigation.session)
            .id(navigation.selected)
    }
}

@main @MainActor
enum MacEditorSwitchTest {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { fail("Timed out switching editors") }
        Task {
            do {
                try await run()
                exit(0)
            } catch { fail("\(error) \((error as NSError).userInfo)") }
        }
        app.run()
    }

    static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("FAIL \(reason)\n".utf8))
        exit(1)
    }

    static func check(_ valid: Bool, _ reason: String) {
        if !valid { fail(reason) }
    }

    static func webView(_ parent: NSView) -> WKWebView? {
        if let web = parent as? WKWebView { return web }
        for child in parent.subviews {
            if let web = webView(child) { return web }
        }
        return nil
    }

    static func run() async throws {
        // Everything lives under the temporary directory created by the runner.
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        let folder = root.appendingPathComponent("fixture")
        let file = folder.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        for kind in [CaptureKind.task, .article, .inbox] {
            let id = UUID()
            guard var item = store.add("测试记录", id: id, kindOverride: kind,
                                       quickMemoText: kind == .inbox ? "测试记录" : nil) else { fail("create") }
            let body = "标题\n\n甲\n\n\n乙"
            if kind == .task { item.taskMarkdown = body }
            else if kind == .article { item.noteMarkdown = body }
            else { item.quickMemoText = body }
            check(store.update(item), "update")
            check(store.delete(id) && !store.records.contains { $0.id == id }, "delete")
            check(store.restoreDeleted(id), "restore")
            let doc = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: file))
            guard let saved = doc.records.first(where: { $0.id == id }) else { fail("missing restored record") }
            let restored = kind == .task ? saved.taskMarkdown : (kind == .article ? saved.noteMarkdown : saved.unifiedNoteText)
            check(restored == body, "restored body mismatch: \(kind)")
            check(store.delete(id), "remove fixture")
        }
        print("PASS create, modify, delete and restore across note, bookmark and task")
        let a = UUID(), b = UUID(), skip = UUID()
        let original = "甲\n\n| 列一 | 列二 |\n| --- | --- |\n| 苏州 | 杭州 |"
        var expected = [a: original, b: "乙", skip: "不应打开"]
        for (id, value) in expected {
            check(store.add(value, id: id, kindOverride: .inbox, quickMemoText: value) != nil, "fixture")
        }
        let nav = Navigation(selected: a)
        let frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: Detail(navigation: nav, store: store))
        window.contentView = content
        window.setContentSize(frame.size)
        window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
        window.orderBack(nil)
        defer { window.close() }

        func ready(_ id: UUID) async throws -> WKWebView {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if nav.selected == id, let web = webView(content), !web.isLoading,
                   let current = try? await web.evaluateJavaScript("currentMarkdown()") as? String,
                   current == expected[id] { return web }
                try await Task.sleep(for: .milliseconds(15))
            }
            fail("Editor did not show expected record after \(nav.visited.count) changes, selected target = \(nav.selected == id)")
        }

        func verifyDisk() throws {
            let doc = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: file))
            check(doc.records.count == expected.count, "Created or lost a record")
            for row in doc.records {
                check(row.unifiedNoteText == expected[row.id], "Record contents changed across a navigation")
            }
        }

        func burst(to destination: UUID) async throws -> WKWebView {
            let previous = nav.visited
            for _ in 0..<6 { nav.jump(skip); nav.jump(destination) }
            check(nav.session.feedback.target?.selection == destination.uuidString, "Last target not highlighted")
            let web = try await ready(destination)
            check(nav.session.feedback.target == nil && nav.visited == previous + [destination],
                  "Intermediate destination committed or highlight stuck")
            try verifyDisk()
            return web
        }

        let first = try await ready(a)
        // Include a warm switch as well as the rapid switches below.
        try await Task.sleep(for: .milliseconds(450))
        // Offscreen WebKit can change activeElement without delivering a DOM
        // blur event. Simulate the IME only after the real editor calls blur()
        // and actually gives up focus. Never end composition on a timer alone.
        let updated = try await first.evaluateJavaScript("""
            noteInput.focus();
            noteInput.blur = function () {
                delete this.blur;
                this.blur();
                if (document.activeElement === this) return;
                setTimeout(() => {
                    this.dispatchEvent(new CompositionEvent('compositionend', {bubbles:true}));
                }, 32);
            };
            noteInput.dispatchEvent(new CompositionEvent('compositionstart', {bubbles:true}));
            noteInput.querySelector('td').textContent = '苏州与上海';
            noteInput.dispatchEvent(new InputEvent('input', {bubbles:true,isComposing:true}));
            currentMarkdown()
            """) as! String
        check(updated.contains("苏州与上海") && updated.contains("杭州"), "Table composition failed")
        expected[a] = updated
        let second = try await burst(to: b)
        print("PASS Mac Chinese composition and table persisted across a rapid burst")

        // No compositionend at all must fail closed with the same editor active.
        _ = try await second.evaluateJavaScript("""
            noteInput.focus();
            noteInput.dispatchEvent(new CompositionEvent('compositionstart', {bubbles:true}));
            """)
        let oldPath = nav.visited
        nav.jump(skip)
        nav.jump(a)
        let settling = ContinuousClock.now + .seconds(4)
        while nav.session.feedback.target != nil && ContinuousClock.now < settling {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(nav.session.feedback.target == nil && nav.visited == oldPath && nav.selected == b,
              "Abandoned an unfinished composition")
        _ = try await second.evaluateJavaScript("""
            noteInput.dispatchEvent(new CompositionEvent('compositionend', {bubbles:true}));
            """)
        print("PASS Unfinished composition blocked navigation and cleared pending highlight")

        // Produce a native undoable change. A fresh record must not inherit it.
        let typed = try await second.evaluateJavaScript("""
            restoreCursor({});
            document.execCommand('insertText', false, '，已修改');
            currentMarkdown()
            """) as! String
        check(typed == "乙，已修改", "Typing into second record failed")
        expected[b] = typed
        let returned = try await burst(to: a)
        let afterUndo = try await returned.evaluateJavaScript("""
            restoreCursor({});
            document.execCommand('undo');
            currentMarkdown()
            """) as! String
        check(afterUndo == updated, "Undo crossed record boundaries")
        print("PASS Last target wins, Markdown round trip and native undo isolation")

        // Block atomic writes by substituting a regular file for the temporary
        // store's parent directory. Observe the real store failure before retry.
        let backup = root.appendingPathComponent("backup")
        try FileManager.default.moveItem(at: folder, to: backup)
        try Data().write(to: folder)
        var failed = false
        let errors = store.$errorMessage.compactMap { $0 }.sink { _ in failed = true }
        defer { errors.cancel() }
        expected[a] = updated + "\n\n保存失败也必须保留"
        _ = try await returned.callAsyncJavaScript("""
            toggleSource();
            rawInput.value = text;
            rawInput.dispatchEvent(new InputEvent('input', {bubbles:true}));
            """, arguments: ["text": expected[a]!], contentWorld: .page)
        let path = nav.visited
        nav.jump(skip)
        nav.jump(b)
        let deadline = ContinuousClock.now + .seconds(5)
        while !failed && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        check(failed && nav.visited == path && nav.selected == a && nav.session.feedback.target == nil,
              "Navigation proceeded or highlight remained after write failure")
        let same = try await ready(a)
        check(same === returned, "Draft editor replaced after failure")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: backup, to: folder)
        let retried = try await burst(to: b)
        let rendered = try await retried.evaluateJavaScript("rawInput.hidden && !noteInput.hidden")
        check(rendered as? Bool == true, "Source mode leaked into another record")
        print("PASS Write failure kept the draft and original selection, retry saved it")

        // Start a real flush before jumping, as when using Save and immediately
        // clicking another category. Do not let the rapid-switch delay mask it.
        try await Task.sleep(for: .milliseconds(230))
        _ = try await retried.evaluateJavaScript("""
            restoreCursor({});
            document.execCommand('insertText', false, '，同时保存');
            """)
        expected[b] = typed + "，同时保存"
        var outcomes: [Bool] = []
        nav.session.flushRecord(b) { outcomes.append($0) }
        _ = try await burst(to: a)
        check(outcomes == [true], "An overlapping save was lost or completed twice")
        print("PASS Concurrent explicit save and navigation each completed once")

        // Exercise several teardown/reuse cycles, then outwait delayed autosave.
        for _ in 0..<3 {
            _ = try await burst(to: b)
            _ = try await burst(to: a)
        }
        try await Task.sleep(for: .milliseconds(600))
        try verifyDisk()
        print("PASS Repeated switching and delayed callbacks preserved all records")

        // A preloaded editor must still publish input through its newly attached
        // message handler even if the user never switches away or presses Save.
        let warmed = try await burst(to: b)
        _ = try await warmed.evaluateJavaScript("""
            restoreCursor({});
            document.execCommand('insertText', false, '，停留自动保存');
            """)
        expected[b]! += "，停留自动保存"
        let timeout = ContinuousClock.now + .seconds(4)
        while store.records.first(where: { $0.id == b })?.unifiedNoteText != expected[b],
              ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(25))
        }
        try verifyDisk()
        print("PASS Warm editor publishes to autosave before leaving")

        // Mirror an attachment arriving from another device while the memo
        // stays open. Resizing must not recreate the editor or lose a draft.
        func expectHeight(_ range: ClosedRange<CGFloat>) async throws {
            let limit = ContinuousClock.now + .seconds(4)
            while !range.contains(warmed.bounds.height) && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(20))
            }
            check(webView(content) === warmed && range.contains(warmed.bounds.height),
                  "Unexpected memo editor height \(warmed.bounds.height), expected \(range)")
        }
        var attached = store.records.first { $0.id == b }!
        let photo = CaptureAttachment.image(Data([1]))
        attached.attachment = photo
        check(store.update(attached), "Add attachment to open memo")
        try await expectHeight(40...68)
        let withBody = try await warmed.evaluateJavaScript("""
            restoreCursor({});
            document.execCommand('insertParagraph');
            document.execCommand('insertText', false, '补充说明');
            currentMarkdown()
            """) as! String
        check(withBody.hasSuffix("补充说明"), "Edit above image")
        try await expectHeight(69...125)
        _ = try await warmed.evaluateJavaScript("toggleSource()")
        try await expectHeight(350...460)
        _ = try await warmed.evaluateJavaScript("toggleSource()")
        try await expectHeight(69...125)
        let saved = await withCheckedContinuation { result in
            nav.session.flushRecord(b) { result.resume(returning: $0) }
        }
        attached = store.records.first { $0.id == b }!
        check(saved && attached.attachment == photo && attached.unifiedNoteText == withBody, "Save attached memo")
        attached.attachment = nil
        check(store.update(attached, recordAttachmentRemoval: true), "Remove attachment")
        try await expectHeight(350...460)
        check(store.undoAttachmentRemoval(in: b), "Restore attachment")
        try await expectHeight(69...125)
        expected[b] = withBody
        try verifyDisk()
        print("PASS Attached memo follows text height, source view, removal and undo without replacing WebKit")

        // A web bookmark can receive a toolbar action before its remark view
        // exists. The same non-memo bridge handles ordinary task descriptions.
        let session = TaskMarkdownEditingSession()
        var body = ""
        session.apply(.table)
        let editor = TaskMarkdownEditor(markdown: Binding(get: { body }, set: { body = $0 }),
                                        session: session, recordID: UUID(), saveChanges: {}, closeEditor: {})
        let remark = NSHostingView(rootView: editor)
        window.contentView = remark
        let limit = ContinuousClock.now + .seconds(5)
        while !body.contains("列 1"), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let web = webView(remark), body.contains("列 1") else { fail("First formatting action lost") }
        let tables = try await web.evaluateJavaScript("noteInput.querySelectorAll('table').length") as? Int
        check(tables == 1, "Toolbar created duplicate tables")
        session.apply(.source)
        let source = try await web.evaluateJavaScript("rawInput.hidden ? null : rawInput.value") as? String
        check(source == body, "Non-memo source formatting did not preserve the table")
        print("PASS Task and bookmark toolbar, including formatting before the editor mounts")
    }
}
