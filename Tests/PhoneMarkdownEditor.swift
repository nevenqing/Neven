import SwiftUI
import WebKit

// Simulator only. Exercise the production UIViewRepresentable and its SwiftUI
// binding without linking the inbox, sync, or shared containers.
@main
struct PhoneMarkdownTest: App {
    var body: some Scene { WindowGroup { TestEditor() } }
}

private struct TestEditor: View {
    private let mode = CommandLine.arguments[1]
    private var memo: Bool { mode == "blank" || mode == "memo" }
    private var autoFocus: Bool { mode == "blank" || mode == "compact" }
    @State private var text = ["blank", "compact"].contains(CommandLine.arguments[1]) ? "" : MarkdownExample.fixture
    @StateObject private var session = PhoneMarkdownSession()
    @State private var keyboardShown = false
    @State private var tappedDeadline = false

    var body: some View {
        let input = PhoneMarkdownEditor(text: $text, session: session, isMemo: memo,
                                        autoFocus: autoFocus, placeholder: "写点什么…", compact: mode == "compact",
                                        deadlineToken: mode == "compact" && text.contains("明天下午三点") ? "明天下午三点" : nil,
                                        onDeadlineTap: { tappedDeadline = true })
        Group {
            if mode == "task" {
                ScrollView { input.frame(height: max(44, session.height)).padding(.horizontal, 18) }
            } else if mode == "compact" {
                input.frame(height: 76).padding(.horizontal, 20)
            } else {
                input.padding(.horizontal, 22)
            }
        }
        .padding(.vertical, 10)
        .preferredColorScheme(mode == "task" ? .dark : .light)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            keyboardShown = true
        }
        .task {
            let report: String
            do {
                report = try await run()
            } catch {
                let details = (error as NSError).userInfo
                report = "FAIL \(mode) \(error) \(details)"
            }
            try? (report + "\n").write(to: .documentsDirectory.appending(path: "\(mode).txt"),
                                       atomically: true, encoding: .utf8)
        }
    }

    private struct Failure: Error { let message: String }

    private func editor(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews {
            if let found = editor(in: child) { return found }
        }
        return nil
    }

    private func hasFocus(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains(where: hasFocus)
    }

    private func wait(_ message: String, until ready: () async throws -> Bool) async throws {
        for _ in 0..<150 {
            if try await ready() { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw Failure(message: message)
    }

    private func run() async throws -> String {
        var web: WKWebView?
        try await wait("No editor page") {
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
                  let view = editor(in: window), !view.isLoading else { return false }
            web = view
            return try await view.evaluateJavaScript("typeof currentMarkdown") as? String == "function"
        }
        guard let web else { throw Failure(message: "No WKWebView") }
        @discardableResult
        func js(_ code: String) async throws -> String {
            let result = try await web.callAsyncJavaScript("""
                const note = document.getElementById('note');
                function check(ok, message) { if (!ok) throw Error(message); }
                \(MarkdownExample.verify)
                \(code)
                """, arguments: ["fixture": MarkdownExample.fixture, "bound": text, "memo": memo],
                contentWorld: .page)
            return result as? String ?? ""
        }
        func flush(_ expected: String) async throws {
            let success = await withCheckedContinuation { result in
                session.flush { result.resume(returning: $0) }
            }
            guard success, text == expected else { throw Failure(message: "Flush lost edits in \(text)") }
        }
        func fit() async throws {
            try await wait("Content clipped or overflowing") {
                try await js("""
                    const height = document.body.classList.contains('inline') ? innerHeight : document.documentElement.scrollHeight;
                    return String(document.documentElement.scrollWidth <= innerWidth + 1 &&
                        (note.lastElementChild?.getBoundingClientRect().bottom ?? 0) <= height + 1 &&
                        innerWidth > 250 && innerWidth < 600);
                    """) == "true"
            }
        }

        try await wait("Initial document or focus") {
            try await js("""
                return String(note.hasAttribute('data-memo') === memo && currentMarkdown() === bound &&
                    (document.activeElement === note) === (bound === ''));
                """) == "true"
        }
        if autoFocus {
            // activeElement alone can pass even when UIKit has no first responder.
            try await wait("No native input focus") { session.focused && hasFocus(web) }
        }
        try await fit()
        try await Task.sleep(for: .milliseconds(autoFocus ? 1200 : 500))
        let size = web.bounds.size
        let keyboardOnLaunch = keyboardShown
        guard web.inputAccessoryView == nil else { throw Failure(message: "Unexpected form controls") }
        if mode == "compact" {
            // The phone restored its 27 pt preheat width after the layout
            // pass. Do not manually trigger layout: the view must recover.
            for _ in 0..<2 {
                web.scrollView.contentOffset.x = 27 - size.width
                try await wait("Quick entry stayed displaced after layout") {
                    abs(web.scrollView.contentOffset.x) < 1
                }
            }
            try await js("""
                const rect = note.getBoundingClientRect();
                check(document.activeElement === note && currentMarkdown() === '', 'empty editor lost focus');
                check(Math.abs(rect.left) < 1 && Math.abs(rect.width - innerWidth) < 1, 'editor not full width');
                check(window.scrollX === 0 && window.scrollY === 0, 'blank entry scrolled');
                """)
            session.insertPlainText("明天下午三点 和客户讨论产品方案")
            try await wait("deadline highlight missing") {
                try await js("return String(CSS.highlights.has('deadline') && deadlineRange?.toString() === '明天下午三点')") == "true"
            }
            try await js("""
                const bounds = deadlineRange.getBoundingClientRect();
                check(bounds.left < 2 && bounds.top < 12, 'first characters misplaced');
                note.dispatchEvent(new MouseEvent('click', {clientX:bounds.left + 5, clientY:bounds.top + 4, bubbles:true}));
                check(currentMarkdown() === '明天下午三点 和客户讨论产品方案', 'date markup persisted');
                """)
            try await wait("date tap lost") { tappedDeadline }
        }
        // Let simctl capture the settled view before changing the document.
        let ready = URL.documentsDirectory.appending(path: "\(mode).ready")
        try Data().write(to: ready)
        try await wait("Screenshot timed out") { !FileManager.default.fileExists(atPath: ready.path) }
        if mode == "compact" {
            try await js("document.execCommand('selectAll'); document.execCommand('delete')")
            try await wait("date highlight not cleared") { try await js("return String(!CSS.highlights.has('deadline'))") == "true" }
            try await js(#"""
                const sample = "明天一起去公园散步。";
                check(plainPhonePaste(sample, renderMarkdown(sample)), 'plain paragraph routed through HTML');
                for (const special of ["**强调**", "正文\n换行", "## 标题", "- 列表", "https://example.com", "\x60代码\x60"]) {
                  check(!plainPhonePaste(special, renderMarkdown(special)), 'Markdown formatting dropped: ' + special);
                }
                const paste = new Event('paste', {bubbles:true, cancelable:true});
                Object.defineProperty(paste, 'clipboardData', {value:{
                  types:['text/plain','text/html'], files:[],
                  getData:type => type === 'text/plain' ? sample : '<b>其他内容</b>'
                }});
                note.dispatchEvent(paste);
                check(paste.defaultPrevented && currentMarkdown() === sample, 'mixed paste changed plain text');
                const cursor = currentNoteSelection();
                check(cursor?.isCollapsed && cursor.anchorOffset === sample.length, 'paste moved insertion point');
                check(document.execCommand('undo') && !currentMarkdown(), 'paste undo lost');
                """#)
            // Use WebKit's edit commands so the input bridge receives every
            // character in one burst, independently of simulator key timing.
            let rapid = try await js("""
                const lines = ['第一行', 'Beta', '第三行', 'Delta', '最后一行'];
                for (const [i, line] of lines.entries()) {
                  if (i) document.execCommand('insertParagraph');
                  for (const c of line) document.execCommand('insertText', false, c);
                }
                const result = currentMarkdown();
                check(result.split(/\\n+/).join('|') === lines.join('|'), 'rapid input dropped text');
                return result;
                """)
            try await wait("Rapid input not published") { text == rapid }
            try await flush(rapid)
            try await js(#"""
                function leftAfterStep(s, end = s.length) { return s.slice(0, sentenceStart(s, end)) + s.slice(end); }
                check(leftAfterStep("第一句。第二句！") === "第一句。", "deleted past sentence");
                check(leftAfterStep("上段\n短段") === "上段\n", "deleted past line");
                check(leftAfterStep("保留。价格是3.14元。") === "保留。", "decimal split");
                check(leftAfterStep("保留.12月交付。") === "保留.", "number after full stop");
                check(leftAfterStep("他说“好的。”继续跟进。") === "他说“好的。”", "removed closing quote");
                check(leftAfterStep("保留。他说“好的。”") === "保留。", "split quoted sentence");
                check(leftAfterStep("保留。删去后面", 5) === "保留。后面", "deleted after caret");
                for (const cluster of ["👩🏽‍💻", "🇨🇳", "e\u0301"]) {
                  check(leftAfterStep("甲" + cluster + "文".repeat(23)) === "甲", "split grapheme");
                  check(leftAfterStep(cluster + "文".repeat(24)) === cluster, "exceeded chunk limit");
                }
                const repeat = {key:"Backspace", repeat:true};
                check(canRepeatBackspace(repeat), "prose cannot accelerate");
                const character = "deleteContentBackward", word = "deleteWordBackward";
                check(deleteStep(null, character, 0) === "native", "single tap accelerated");
                let press;
                for (let i = 1; i <= 20; i++) {
                  press = nextBackspace(press, i * 100);
                  check(deleteStep(press, character, i * 100) === "native", "premature acceleration");
                }
                press = nextBackspace(press, 2100);
                check(deleteStep(press, character, 2100) === "chunk", "character-only repeat failed");
                check(deleteStep(nextBackspace(press, 2900), character, 2900) === "native", "stale repeat");
                check(deleteStep(press, word, 2101) === "chunk", "word repeat failed");
                press.handled = word; press.at = 2101;
                check(deleteStep(press, word, 2102) === "twin", "duplicate word deletion");
                check(deleteStep(press, word, 2300) === "native", "later native word deletion blocked");
                heldBackspace = press;
                note.dispatchEvent(new KeyboardEvent("keyup",{key:"Backspace"}));
                check(heldBackspace === null, "repeat survived key up");
                for (const flag of [{repeat:false}, {altKey:true}, {metaKey:true}, {isComposing:true}]) {
                  check(!canRepeatBackspace({...repeat,...flag}), "normal key accelerated");
                }
                note.dispatchEvent(new CompositionEvent("compositionstart", {bubbles:true}));
                check(!canRepeatBackspace(repeat), "marked text accelerated");
                note.dispatchEvent(new CompositionEvent("compositionend", {bubbles:true}));
                getSelection().selectAllChildren(note);
                check(!canRepeatBackspace(repeat), "selection accelerated");
                """#)
            try await js("document.execCommand('selectAll'); document.execCommand('delete')")
            try await wait("Rapid input not cleared") { text.isEmpty }
            try await js(#"""
                for (const [value, start] of [["甲\n乙丙", 2], ["甲\n\n乙丙", 3], ["🌿乙丙", 2]]) {
                  setMarkdown(value, false, -1);
                  resumeQuickEntry(value, start, start + 1, "");
                  check(getSelection().toString() === "乙", "native selection moved on handoff");
                }
                setMarkdown("甲**乙**丙", false, -1);
                resumeQuickEntry("甲**乙**丙", 6, 6, "");
                const cursor = getSelection();
                check(noteTextOffset(cursor.focusNode, cursor.focusOffset) === 2, "inserted markup moved caret");
                setMarkdown("- ", false, -1);
                resumeQuickEntry("- ", 2, 2, "");
                check(!!closestListItem(getSelection().focusNode), "caret outside new list");
                setMarkdown("", false, -1);
                focusPhone(true);
                applyMemoFormat("checklist");
                check(!!note.querySelector("li input"), "missing new checklist");
                const deletion = new InputEvent("beforeinput", {
                    inputType:"deleteContentBackward", bubbles:true, cancelable:true
                });
                note.dispatchEvent(deletion);
                check(deletion.defaultPrevented && !note.querySelector("li,input") && !currentMarkdown(),
                      "soft backspace left a checklist marker");
                check(document.activeElement === note && currentNoteSelection()?.isCollapsed,
                      "soft backspace lost editing focus");
                """#)
        }
        if autoFocus {
            try await js(#"""
                check(document.activeElement === note && !currentMarkdown(), 'autofocus lost');
                if (memo) {
                    const title = getComputedStyle(note.firstElementChild);
                    check(title.fontWeight === '600' && !title.fontFamily.includes('Songti') &&
                          title.fontSize === title.getPropertyValue('--title-size').trim(), 'memo title style');
                }
                const paste = new Event('paste', {bubbles:true, cancelable:true});
                Object.defineProperty(paste, 'clipboardData', {value: {getData: () => fixture}});
                note.dispatchEvent(paste);
                verify(note, '点击直接录音');
                """#)
            try await fit()
            try await flush(try await js("return currentMarkdown()"))
            if mode == "compact" {
                try await js("""
                    const cell = note.querySelector("td");
                    getSelection().collapse(cell.firstChild, 0);
                    check(!canRepeatBackspace({key:"Backspace", repeat:true}), "table accelerated");
                    """)
            }
            if !web.scrollView.isScrollEnabled || !text.contains("表盘一键录音") {
                throw Failure(message: "Pasted content unavailable")
            }
            session.dismissKeyboard()
            try await wait("Keyboard dismissal") { !session.focused && !hasFocus(web) }
            if mode == "compact" {
                // Simulate a page that cannot accept the first focus request.
                // There must be no second tap, even with an existing draft.
                let draft = text
                keyboardShown = false
                func missFirstRequest() async throws {
                    try await js("note.inert = true; window.missedFocus = false; note.focus = () => { window.missedFocus = true; };")
                    session.focus()
                    try await wait("No focus attempt") { try await js("return String(window.missedFocus)") == "true" }
                }
                try await missFirstRequest()
                try await js("delete note.focus; note.inert = false")
                try await wait("Missed request left quick entry without input") {
                    session.focused && hasFocus(web) && (!keyboardOnLaunch || keyboardShown)
                }
                try await js("check(document.activeElement === note, 'focus recovery not exercised')")
                try await flush(draft)
                session.dismissKeyboard()
                try await wait("Dismiss after recovery") { !session.focused && !hasFocus(web) }

                // Closing while the page is unavailable must cancel the retry.
                try await missFirstRequest()
                session.dismissKeyboard()
                try await js("delete note.focus; note.inert = false")
                try await Task.sleep(for: .milliseconds(550))
                if session.focused || hasFocus(web) { throw Failure(message: "Cancelled focus reopened keyboard") }
            }
            session.focus()
            try await wait("Refocus") { session.focused && hasFocus(web) }
            return "PASS \(mode) \(size), autofocus, keyboardDidShow=\(keyboardOnLaunch), paste, dismiss and refocus"
        }

        let saved = try await js(#"""
            check(currentMarkdown() === fixture, 'initial source changed');
            check(matchMedia('(prefers-color-scheme: dark)').matches === !memo, 'wrong appearance');
            const css = getComputedStyle(note);
            const em = parseFloat(getComputedStyle(document.documentElement).fontSize);
            check(Math.abs(parseFloat(css.lineHeight) / em - 1.55) < .01, 'inconsistent body line height');
            const cell = verify(note, '点击直接录音');
            note.focus();
            getSelection().selectAllChildren(cell);
            check(document.execCommand('insertText', false, '录音 | 停止 🎙️'), 'cannot edit');
            check(currentMarkdown().includes('录音 \\| 停止 🎙️'), 'pipe not escaped');
            return currentMarkdown();
            """#)
        try await wait("Input did not publish") { text == saved }
        try await flush(saved)
        try await js("check(document.execCommand('undo'), 'undo failed'); verify(note, '点击直接录音')")
        try await flush(MarkdownExample.fixture)
        try await js("check(document.execCommand('redo'), 'redo failed'); verify(note, '录音 | 停止 🎙️')")
        try await flush(saved)
        try await js(#"""
            getSelection().selectAllChildren(note);
            const copy = new Event('copy', {bubbles:true,cancelable:true}), copied = {};
            Object.defineProperty(copy, 'clipboardData', {value: {setData: (k,v) => copied[k] = v}});
            note.dispatchEvent(copy);
            check(copied['text/plain'] === bound && copied['text/html'].includes('<table'), 'copy lost tables');
            """#)
        session.apply("source")
        try await wait("Failed to focus source mode") { session.isSource && session.focused && hasFocus(web) }
        // Skip the input event to exercise flush with an edit still pending in WebKit.
        let source = try await js(#"""
            check(!rawInput.hidden && rawInput.value === bound, 'wrong source');
            rawInput.value += '\n\n## 新增标题\n\n[无效](javascript:alert(1))';
            return rawInput.value;
            """#)
        try await flush(source)
        session.apply("source")
        try await wait("Failed to exit source mode") { !session.isSource }
        try await js(#"""
            verify(note, '录音 | 停止 🎙️');
            check(note.querySelector('h2')?.textContent === '新增标题', 'source edit lost');
            check(note.querySelectorAll('a[href]').length === 1, 'unsafe link enabled');
            """#)
        try await fit()
        try await flush(source)
        text = "短文"
        try await wait("Editor did not shrink after binding update") {
            guard session.height < 120 else { return false }
            return try await js("return currentMarkdown()") == "短文"
        }
        // A tap below the body appends even if the previous selection was at
        // the start. It must not replace the text or add an empty paragraph.
        try await js("getSelection().collapse(note, 0)")
        try await js("focusPhone(true)")
        try await js("document.execCommand('insertText', false, '续写')")
        try await flush("短文续写")
        session.apply("source")
        try await wait("Source editor not focused") { session.isSource && session.focused }
        try await js("rawInput.setSelectionRange(0, 0)")
        try await js("focusPhone(true)")
        try await js("check(rawInput.selectionStart === rawInput.value.length, 'source caret did not move to end')")
        session.apply("source")
        try await wait("Source mode remained active") { !session.isSource }
        try await flush("短文续写")
        if memo {
            session.dismissKeyboard()
            try await wait("Memo keyboard dismissal") { !session.focused }
            let paragraph = String(repeating: "这是一段连续的语音记录。", count: 5)
            text = paragraph
            try await wait("Long first paragraph still styled as a heading") {
                try await js("return String(note.hasAttribute('data-prose') && currentMarkdown() === bound)") == "true"
            }
            text = "# " + paragraph
            try await wait("Explicit heading lost") {
                try await js("return String(!note.hasAttribute('data-prose') && !!note.querySelector('h1'))") == "true"
            }
        }
        let columns = Array(repeating: "列", count: 12).joined(separator: "|")
        text = columns + "\n" + columns.replacingOccurrences(of: "列", with: "---")
        try await wait("Missing wide table") { try await js("return currentMarkdown()") == text }
        try await fit()
        try await js("""
            const frame = note.querySelector('.md-table');
            check(frame.scrollWidth > frame.clientWidth, 'wide table not independently scrollable');
            """)
        let wide = text
        try await js("note.focus(); moveToCell(note.querySelector('th'))")
        try await wait("Missing table toolbar") { session.tableActions.contains(.deleteTable) }
        guard !session.tableActions.contains(.deleteRow) else { throw Failure(message: "Only header left") }
        session.apply("table.addRow")
        try await wait("Missing row") { session.tableActions.contains(.deleteRow) }
        let withRow = text
        try await js("""
            requestTableMenu(note.querySelector('td'));
            moveToCell(note.querySelector('th'));
            """)
        try await wait("Long press actions") { session.tableMenu.contains(.deleteTable) }
        session.apply("menu.deleteTable")
        try await wait("Table not removed") { text.isEmpty && session.tableActions.isEmpty }
        try await flush("")
        try await js("check(document.execCommand('undo'), 'undo table deletion')")
        try await wait("Undo table lost edits") { text == withRow }
        try await js("check(document.execCommand('undo'), 'undo insertion')")
        try await flush(wide)
        try await js(#"""
            function enter() {
                const event = new InputEvent("beforeinput", {
                    inputType:"insertParagraph", bubbles:true, cancelable:true
                });
                if (note.dispatchEvent(event)) document.execCommand("insertParagraph");
            }
            setMarkdown("标题\n\n- [x] 甲", memo, -1);
            note.focus();
            getSelection().collapse(note.querySelector("li").lastChild, note.querySelector("li").lastChild.length);
            enter();
            document.execCommand("insertText", false, "乙");
            check(note.querySelectorAll("li input").length === 2, "lost checklist");
            enter();
            enter();
            document.execCommand("insertText", false, "丙");
            enter();
            enter();
            document.execCommand("insertText", false, "丁");
            check(currentMarkdown().endsWith("- [x] 甲\n- [ ] 乙\n\n丙\n\n\n丁"), "return: " + currentMarkdown());
            """#)
        try await flush(try await js("return currentMarkdown()"))
        return "PASS \(mode) \(size), tables, deletion, links, edit, undo/redo, copy, source, flush and resize"
    }
}
