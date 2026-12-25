import AppKit
import WebKit

// Compile the shipping editor alone. No access to the pasteboard, journal, or app data.
enum RecordAttachmentPicker {
    struct Input {}
    static func inputs(from _: NSPasteboard) -> [Input] { [] }
}
enum JournalInput {
    static func validDay(_: String) -> Bool { false }
}
extension Notification.Name {
    static let openJournalDay = Notification.Name("test.openJournalDay")
}

@main @MainActor
final class MarkdownEditorTest: NSObject, WKScriptMessageHandler {
    private var lastSource: String?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let source = message.body as? String { lastSource = source }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { fail("WebKit timed out") }
        Task { @MainActor in
            do {
                try await MarkdownEditorTest().run()
                print("PASS Markdown rendering, editing, paste, serialization and snapshots")
                exit(EXIT_SUCCESS)
            } catch {
                let details = (error as NSError).userInfo
                fail(details["WKJavaScriptExceptionMessage"] as? String ?? "\(error) \(details)")
            }
        }
        app.run()
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("FAIL \(message)\n".utf8))
        exit(EXIT_FAILURE)
    }

    private func run() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: TaskMarkdownEditor.Coordinator.channel)
        // Never order the window on screen or activate this process.
        let frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        func openEditor() async throws -> WKWebView {
            let page = WKWebView(frame: frame, configuration: config)
            window.contentView = page
            page.loadHTMLString(TaskMarkdownEditor.editorPage, baseURL: nil)
            while page.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            return page
        }
        var view = try await openEditor()

        func evaluate(_ code: String, _ args: [String: Any] = [:]) async throws -> Any? {
            try await view.callAsyncJavaScript("""
                const note = document.getElementById('note');
                function check(ok, message) { if (!ok) throw Error(message); }
                \(code)
                """, arguments: args, contentWorld: .page)
        }

        _ = try await evaluate("setMarkdown(source, false, 0)", ["source": Self.fixture])
        for (name, width, dark) in [("light", 720, false), ("dark", 720, true), ("narrow", 360, false)] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: 600))
            try await Task.sleep(for: .milliseconds(120))
            let height = try await evaluate(#"""
                check(innerWidth === width, 'unexpected viewport width ' + innerWidth);
                check(matchMedia('(prefers-color-scheme: dark)').matches === dark, 'wrong color scheme');
                check(document.documentElement.scrollWidth <= innerWidth + 1, 'page overflow');
                return Math.ceil(note.lastElementChild.getBoundingClientRect().bottom + 16);
                """#, ["width": width, "dark": dark])
            guard let height = height as? Int else { Self.fail("Missing content height") }
            window.setContentSize(NSSize(width: width, height: height))
            let image = try await view.takeSnapshot(configuration: nil)
            guard let data = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
            else { Self.fail("Unable to encode \(name) snapshot") }
            let output = Bundle.main.executableURL!.deletingLastPathComponent()
            try png.write(to: output.appendingPathComponent("\(name).png"))
        }

        let saved = try await evaluate(Self.verify + Self.edit, ["source": Self.fixture])
        guard let saved = saved as? String, lastSource == saved else {
            Self.fail("Input event did not publish edited Markdown to the Swift bridge")
        }
        _ = try await evaluate(Self.verify + Self.edgeCases, ["source": Self.fixture])
        _ = try await evaluate(Self.keyboard)
        // Match TaskMarkdownEditor: a different record gets a fresh page.
        // Replacing its DOM alone lets WebKit coalesce the previous fixture's
        // typing and the next record's table deletion into one undo group.
        view = try await openEditor()
        _ = try await evaluate(Self.tableActions)
        _ = try await evaluate(Self.formats)
        for memo in [false, true] {
            for format in ["checklist", "bullets", "ordered"] {
                view = try await openEditor()
                window.makeFirstResponder(view)
                _ = try await evaluate("""
                    setMarkdown('', memo, 0); restoreCursor({}); applyMemoFormat(format);
                    check(note.querySelector("li") && currentMarkdown(), "list not inserted");
                    """, ["memo": memo, "format": format])
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
                view.keyDown(with: event)
                try await Task.sleep(for: .milliseconds(120))
                _ = try await evaluate("""
                    check(!note.querySelector('li,input') && !currentMarkdown(), 'first Backspace: ' + note.innerHTML);
                    check(currentNoteSelection()?.isCollapsed, 'lost caret');
                    """)
                guard lastSource == "" else { Self.fail("Empty list deletion was not published") }
                _ = try await evaluate("""
                    document.execCommand('insertText', false, '继续输入');
                    check(currentMarkdown() === '继续输入', 'list marker returned');
                    """)
            }
        }
        view = try await openEditor()
        func enter() async throws {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            view.keyDown(with: event)
            try await Task.sleep(for: .milliseconds(100))
        }
        for memo in [false, true] {
            for format in ["plain", "checklist", "bullets", "ordered"] {
                view = try await openEditor()
                window.makeFirstResponder(view)
                _ = try await evaluate("""
                    setMarkdown('', memo, 0); restoreCursor({});
                    if (format !== 'plain') applyMemoFormat(format);
                    """, ["memo": memo, "format": format])
                for part in ["甲", "", "乙", "", "", "丙"] {
                    if part.isEmpty { try await enter() }
                    else { _ = try await evaluate("document.execCommand('insertText', false, part)", ["part": part]) }
                }
                _ = try await evaluate(#"""
                    const expected = {plain:'甲\n\n乙\n\n\n丙', checklist:'- [ ] 甲\n- [ ] 乙\n\n丙',
                                      bullets:'- 甲\n- 乙\n\n丙', ordered:'1. 甲\n2. 乙\n\n丙'}[format];
                    check(currentMarkdown() === expected, format + ': ' + currentMarkdown());
                    setMarkdown(expected, memo, 0);
                    if (format === 'plain') check(note.querySelectorAll('p').length === 4, 'lost blank line');
                    if (format === 'checklist') check(note.querySelectorAll('input').length === 2, 'lost check');
                    note.lastChild.append('丁');
                    check(currentMarkdown() === expected + '丁', 'edit after reopen');
                    """#, ["memo": memo, "format": format])
            }
        }
        for offset in 0...2 {
            view = try await openEditor()
            window.makeFirstResponder(view)
            _ = try await evaluate("""
                setMarkdown('- [x] 甲乙', false, 0); note.focus();
                getSelection().collapse(note.querySelector('li').lastChild, offset);
                """, ["offset": offset])
            try await enter()
            _ = try await evaluate(#"""
                const expected = ['- [ ] \n- [x] 甲乙','- [x] 甲\n- [ ] 乙','- [x] 甲乙\n- [ ] '][offset];
                check(currentMarkdown() === expected, 'split: ' + currentMarkdown());
                check(document.execCommand('undo') && currentMarkdown() === '- [x] 甲乙', 'split undo');
                check(document.execCommand('redo') && currentMarkdown() === expected, 'split redo');
                """#, ["offset": offset])
        }
        print("PASS native Return, list continuation, blank line persistence and completed splits")
        view = try await openEditor()
        _ = try await evaluate(Self.checklistDeletion)
        print("PASS single native Backspace, checklist boundaries, soft deletion, undo and redo")
    }

    private static let checklistDeletion = #"""
    const selection = getSelection();
    function place(source, index = 0) {
        setMarkdown(source, false, 0);
        note.focus();
        const box = note.querySelectorAll("input")[index];
        selection.collapse(box.nextSibling, 1);
        return box;
    }
    function erase() {
        const event = new InputEvent("beforeinput", {inputType:"deleteContentBackward",cancelable:true,bubbles:true});
        note.dispatchEvent(event);
        return event.defaultPrevented;
    }
    for (const [source, index, expected] of [
        ["- [x]", 0, ""],
        ["- [x] 甲\n- [ ]\n- 乙", 1, "- [x] 甲\n- 乙"],
        ["- [x] 甲\n\n- [ ]", 1, "- [x] 甲"],
        ["- 父\n  - [ ]\n- 乙", 0, "- 父\n- 乙"],
        ["1. [ ]\n2. 乙", 0, "1. 乙"],
        ["---\n\n- [ ]", 0, "---"],
        ["前言\n\n- [ ]\n\n后文", 0, "前言\n\n后文"],
        ["- [ ] **文字**", 0, "- **文字**"],
        ["- [ ] ![图](https://example.org/a.png)", 0, "- ![图](https://example.org/a.png)"]
    ]) {
        place(source, index);
        check(erase() && currentMarkdown() === expected, source + " -> " + currentMarkdown());
        check(document.execCommand("undo") && currentMarkdown() === source, "undo: " + currentMarkdown());
        check(document.execCommand("redo") && currentMarkdown() === expected, "redo: " + currentMarkdown());
    }
    const box = place("- [ ] 文字");
    const text = box.parentElement.lastChild;
    selection.collapse(text, 1);
    check(!erase(), "intercepted ordinary character deletion");
    selection.setBaseAndExtent(text, 0, text, text.length);
    check(!erase(), "intercepted text selection");
    selection.collapse(box.nextSibling, 1);
    note.dispatchEvent(new Event("compositionstart"));
    check(!erase() && currentMarkdown() === "- [ ] 文字", "intercepted IME deletion");
    note.dispatchEvent(new Event("compositionend"));
    const empty = place("- [ ]");
    selection.selectAllChildren(empty.parentElement);
    check(erase() && !currentMarkdown(), "selected empty checklist not removed");
    """#

    private static let fixture = #"""
    ### Apple Watch

    | 收集方式 | 状态 | 目前能力 |
    |---|---|---|
    | 表盘一键录音 | ✅ 已实现 | 点击直接录音 |
    | 双指互点录音 | ✅ 已实现 | 通过辅助触控和快捷指令开始、结束录音 |
    | 离线录音 | ✅ 已实现 | 本地暂存，重连后传输 |
    | 自动转写 | 🟡 已实现，需提升稳定性 | iPhone 转写后存入速记，失败保留录音 |
    | 长时间环境录音 | ⚪️ 未实现 | 暂时不建议做 |

    手表是目前最符合随手记产品理念的一个入口，几乎不需要打断当前正在做的事情。

    ### iPhone

    | 收集方式 | 状态 | 目前能力 |
    |:---|:---:|---:|
    | **快速输入** | ✅ 已实现 | 文字 \| 语音 |
    | 分享菜单 | 🟡 测试中 | 保存[链接](https://example.org/) |
    """#

    private static let verify = #"""
    function verify(root, expected, phoneLabel = '分享菜单') {
        const tables = root.querySelectorAll('table');
        const headings = Array.from(root.querySelectorAll('h3'), h => h.textContent.trim());
        check(tables.length === 2 && headings.join(',') === 'Apple Watch,iPhone', 'tables or headings lost');
        const [watch, phone] = tables;
        for (const table of tables) {
            const titles = Array.from(table.querySelectorAll('thead th'), th => th.textContent.trim());
            check(titles.join(',') === '收集方式,状态,目前能力', 'wrong headers');
            check(Array.from(table.rows).every(row => row.cells.length === 3), 'wrong column count');
        }
        check(watch.rows.length === 6 && phone.rows.length === 3, 'wrong row count');
        check(watch.rows[1].cells[2].textContent.trim() === expected, 'edited text lost');
        check(phone.rows[2].cells[0].textContent.trim() === phoneLabel, 'second edit lost');
        check(watch.rows[4].cells[1].textContent.includes('🟡 已实现'), 'lost emoji');
        check(phone.rows[1].cells[2].textContent.trim() === '文字 | 语音', 'escaped pipe lost');
        check(phone.querySelector('strong')?.textContent === '快速输入' &&
              phone.querySelector('a')?.href === 'https://example.org/', 'lost inline formatting');
        if (root.isConnected) {
            for (const row of [phone.rows[0], phone.rows[1]]) {
                const align = Array.from(row.cells, cell => getComputedStyle(cell).textAlign);
                check(align.join(',') === 'left,center,right', 'wrong alignment ' + align);
            }
        }
        return watch.rows[1].cells[2];
    }
    """#

    private static let edit = #"""
    verify(renderMarkdown(source), '点击直接录音');
    check(currentMarkdown() === source, 'opening a note changed its source');
    const cell = verify(note, '点击直接录音');
    note.focus();
    getSelection().selectAllChildren(cell);
    const edited = '点击录音 | 再次点击停止 🎙️';
    check(document.execCommand('insertText', false, edited), 'cannot edit table cell');
    getSelection().selectAllChildren(note.querySelectorAll('table')[1].rows[2].cells[0]);
    check(document.execCommand('insertText', false, '分享面板'), 'cannot edit aligned table');
    const saved = currentMarkdown();
    check(saved.includes('点击录音 \\| 再次点击停止'), 'literal pipe not escaped');
    setMarkdown(saved, false, 0);
    verify(note, edited, '分享面板');
    return saved;
    """#

    private static let edgeCases = #"""
    const text = [
        '版本 A | 版本 B', '普通文字 | 不应成为表格', '',
        '~~~md', '| a | b |', '|---|---|', '| 1 | 2 |', '~~~', '',
        '- [x] 完成', '  - [ ] 下一步', '    1. 检查', '',
        '[日记](suishou-journal://day/2026-12-01)', '',
        '[坏链接](javascript:alert(1)) [凭证](https://u:p@example.org/)',
        '<script>window.injected = 1</script><img src=x onerror="window.injected=1">'
    ].join('\n');
    setMarkdown(text, false, 0);
    for (let pass = 0; pass < 2; pass++) {
        check(!note.querySelector('table') && note.textContent.includes('版本 A | 版本 B'), 'false table');
        check(note.querySelector('pre code')?.textContent.includes('|---|---|'), 'lost fenced code');
        const boxes = note.querySelectorAll('input[type=checkbox]');
        check(boxes.length === 2 && boxes[0].checked && boxes[1].checked === !!pass, 'task list state lost');
        check(note.querySelector('ul ul ol li')?.textContent.includes('检查'), 'nested list lost');
        check(!window.injected && !note.querySelector('script,img,[onerror]'), 'unsafe markup');
        check(note.querySelectorAll('a[href]').length === 1 &&
              note.querySelector('a[href]').href === 'suishou-journal://day/2026-12-01', 'unsafe or missing link');
        if (!pass) {
            boxes[1].click();
            setMarkdown(currentMarkdown(), false, 0);
        }
    }
    setMarkdown('正文内容', false, 0);
    const bodyStyle = element => {
        const css = getComputedStyle(element);
        return [css.fontSize, css.lineHeight, css.fontFamily, css.marginBottom].join('|');
    };
    const expectedBody = bodyStyle(note.firstElementChild);
    check(expectedBody.startsWith('15px|25.5px|'), 'Mac body typography changed');
    setMarkdown('同一标题\n\n正文内容', true, 0);
    const titleStyle = getComputedStyle(note.firstElementChild);
    check(titleStyle.fontSize === '20px' && titleStyle.fontWeight === '600' &&
          titleStyle.lineHeight === '28px' && titleStyle.marginBottom === '12px' &&
          !titleStyle.fontFamily.includes('Songti'), 'Mac title typography changed');
    check(bodyStyle(note.lastElementChild) === expectedBody, 'Mac memo body differs from task body');
    setMarkdown('速记标题\n' + source, true, 0);
    check(note.firstElementChild.textContent === '速记标题' && note.querySelectorAll('table').length === 2,
          'memo title disrupted tables');
    setMarkdown('甲 | 乙\n--- | ---\n1 | 2', true, 0);
    check(note.querySelector('table')?.rows.length === 2, 'table at start of memo split into title');
    for (const memo of [false, true]) {
        setMarkdown('', memo, 0);
        restoreCursor({});
        const paste = new Event('paste', { bubbles: true, cancelable: true });
        const clipboard = { getData: type => type === 'text/plain' ? source : '' };
        Object.defineProperty(paste, 'clipboardData', { value: clipboard });
        note.dispatchEvent(paste);
        check(paste.defaultPrevented, 'editor ignored paste');
        for (const stage of ['paste', 'reopen']) {
            if (stage === 'reopen') setMarkdown(currentMarkdown(), memo, 0);
            try {
                verify(note, '点击直接录音');
            } catch (error) {
                throw Error((memo ? 'memo ' : 'task ') + stage + ': ' + error + ' ' + note.innerHTML.slice(0, 120));
            }
        }
    }
    """#

    private static let keyboard = #"""
    function press(key, shiftKey = false, metaKey = false) {
        const event = new KeyboardEvent('keydown', {key, shiftKey, metaKey, cancelable:true, bubbles:true});
        document.activeElement.dispatchEvent(event);
        check(event.defaultPrevented, 'unhandled key ' + key);
    }
    const type = value => check(document.execCommand('insertText', false, value), 'cannot type');
    for (const memo of [true, false]) {
        setMarkdown('', memo, 0);
        restoreCursor({});
        type('| 标题 | 金额 |');
        document.execCommand('insertParagraph');
        type('|---|---:|');
        press('Enter');
        type('苹果');
        press('Tab');
        type('12');
        press('Tab');
        check(note.querySelector('table')?.rows.length === 3, 'Tab did not add a row');
        press('Tab');
        press('Tab', true);
        type('梨');
        press('Tab');
        type('6');
        press('Enter');
        type('表后正文');
        const expected = '| 标题 | 金额 |\n| --- | ---: |\n| 苹果 | 12 |\n| 梨 | 6 |\n\n表后正文';
        check(currentMarkdown() === expected, 'table navigation changed data');
        press('m',true,true);
        check(!rawInput.hidden && rawInput.value === expected, 'missing source');
        rawInput.value += '\n\n## 总计';
        rawInput.dispatchEvent(new Event('input'));
        check(finishEditing() === rawInput.value, 'cannot save from source');
        press('m',true,true);
        check(note.querySelector('h2')?.textContent === '总计', 'cannot return to rich editing');
        getSelection().selectAllChildren(note);
        const copy = new Event('copy', {bubbles:true,cancelable:true});
        const copied = {};
        Object.defineProperty(copy, 'clipboardData', { value: { setData: (type, value) => copied[type] = value } });
        note.dispatchEvent(copy);
        check(copied['text/plain'] === currentMarkdown(), 'full copy lost table delimiters');
    }
    setMarkdown('', true, 0);
    applyMemoFormat('table');
    type('分类');
    check(note.querySelector('th')?.textContent === '分类', 'toolbar did not focus table header');
    """#

    private static let tableActions = #"""
    const source = '开头\n\n| 名字 | **金额** |\n|---|---:|\n| 甲 | 2 |\n| 乙 | 3 |\n\n结尾';
    const table = () => note.querySelector("table");
    const invoke = (action, row = 1, col = 1) => {
        const target = table().rows[row].cells[col];
        const event = new MouseEvent("contextmenu", {bubbles:true,cancelable:true});
        target.dispatchEvent(event);
        check(event.defaultPrevented && menuCell === target, "missing table menu");
        moveToCell(note.firstElementChild);
        applyMemoFormat("menu." + action);
    };
    const undo = () => {
        check(document.execCommand("undo"), "table undo unavailable");
        check(currentMarkdown() === source, "undo lost source: " + currentMarkdown());
    };
    for (const memo of [true, false]) {
        setMarkdown(source, memo, 0);
        restoreCursor({});
        invoke("deleteTable");
        check(!table() && currentMarkdown() === "开头\n\n结尾", "delete merged paragraphs " + note.innerHTML);
        undo();
        invoke("addRow");
        check(table().rows.length === 4 && table().rows[2].cells[1].dataset.align === "right", "row insert");
        undo();
        invoke("addColumn", 0, 0);
        check(table().rows[2].cells.length === 3 && table().rows[2].cells[2].textContent === "3", "column insert");
        undo();
        invoke("deleteColumn", 1, 0);
        check(table().rows[0].cells.length === 1 && table().querySelector("strong") && currentMarkdown().includes("---:"), "lost remaining column");
        undo();
        invoke("deleteRow", 0, 1);
        check(table().rows[0].cells[0].textContent === "甲" && table().rows.length === 2, "header promotion");
        undo();
        moveToCell(table().rows[0].cells[0]);
        check(!eraseBlankTable(), "erased real data");
        requestTableMenu(table().rows[0].cells[0]);
        setMarkdown("| 列 1 | | |\n|---|---|---|\n| | | |", memo, 0);
        check(!editMenuTable("deleteTable") && table(), "acted on a stale table");
        moveToCell(table().rows[0].cells[0]);
        note.dispatchEvent(new KeyboardEvent("keydown",{key:"Backspace",bubbles:true,cancelable:true}));
        check(!table() && !currentMarkdown(), "blank table not deleted: " + note.innerHTML);
        check(document.execCommand("undo") && table(), "cannot undo blank deletion");
        moveToCell(table().rows[0].cells[0]);
        const backspace = new InputEvent("beforeinput", {inputType:"deleteContentBackward",cancelable:true,bubbles:true});
        note.dispatchEvent(backspace);
        check(backspace.defaultPrevented && !table(), "soft keyboard backspace ignored");
        setMarkdown(source + "\n\n| 另一张 |\n| --- |", memo, 0);
        requestTableMenu(note.querySelectorAll("table")[1].rows[0].cells[0]);
        moveToCell(table().rows[0].cells[0]);
        editMenuTable("deleteTable");
        check(currentMarkdown() === source, "deleted the wrong table or merged surrounding text");
    }
    """#

    private static let formats = #"""
    const nested = Array.from({length:12}, (_,i) => '  '.repeat(i)+'- 层级 '+i).join('\n');
    const original = [
        '标题\n===', '> **粗体 _斜体_** ~~删除~~', nested, '---',
        '| 语法 | 链接 |\n|---|---|\n| ' + '\x60a\\|b\x60<br>换行 | [文档][doc] |',
        '![远程图片](https://example.org/image.png)', '[doc]: https://example.org/'
    ].join('\n\n');
    setMarkdown(original, false, 0);
    check(note.querySelector('h1') && note.querySelector('blockquote strong em') &&
          note.querySelector('del') && note.querySelector('hr'), 'block formatting lost');
    check(note.querySelectorAll('li').length === 12, 'deep list was truncated');
    check(note.querySelector('.md-image') && !note.querySelector('img'), 'image loaded without consent');
    note.querySelector('td').append('追加');
    setMarkdown(currentMarkdown(), false, 0);
    check(note.querySelector('td code')?.textContent === 'a|b' && note.querySelector('td br') &&
          note.querySelector('td a')?.href === 'https://example.org/', 'rich table did not round trip');
    check(currentMarkdown().includes(nested), 'editing a table rewrote an unrelated list');
    const wide = Array(14).fill('列').join('|')+'\n'+Array(14).fill('---').join('|');
    setMarkdown(wide, false, 0);
    const frame = note.querySelector('.md-table');
    check(frame.scrollWidth > frame.clientWidth && document.documentElement.scrollWidth <= innerWidth+1,
          'wide table must scroll within its own frame');
    """#
}
