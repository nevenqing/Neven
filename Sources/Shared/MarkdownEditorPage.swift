import Foundation

enum MarkdownTableAction: String, Identifiable, CaseIterable {
    case addRow, addColumn, deleteRow, deleteColumn, deleteTable

    var id: String { rawValue }
    var icon: NevenActionIcon {
        switch self {
        case .addRow: .rowAdd
        case .addColumn: .columnAdd
        case .deleteRow: .rowRemove
        case .deleteColumn: .columnRemove
        case .deleteTable: .trash
        }
    }

    var title: String {
        switch self {
        case .addRow: "在下方插入行"
        case .addColumn: "在右侧插入列"
        case .deleteRow: "删除当前行"
        case .deleteColumn: "删除当前列"
        case .deleteTable: "删除表格"
        }
    }

    static func available(_ message: [String: Any]) -> [Self] {
        guard let rows = message["rows"] as? Int, rows > 0,
              let columns = message["columns"] as? Int, columns > 0 else { return [] }
        return allCases.filter { ($0 != .deleteRow || rows > 1) && ($0 != .deleteColumn || columns > 1) }
    }
}

enum MarkdownEditorPage {
    // The page renders only Markdown text via DOM APIs, and the bridge never interpolates draft text as JavaScript.
    private static func bundledScript(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source
    }

    #if os(macOS)
    // Mac notes keep their first line in the Markdown document. Match the
    // separate native title and body spacing used by tasks and bookmarks.
    private static let documentStyles = """
        #note { line-height: 1.7; }
        #note[data-memo] > :is(p, div:not(.md-table), h1):first-child {
          font: 600 20px/28px -apple-system, BlinkMacSystemFont, sans-serif;
          margin-bottom: 12px;
        }
        """
    #else
    // The phone bridge injects Dynamic Type metrics for its native title style.
    private static let documentStyles = ""
    #endif

    static let editorPage = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src https:; base-uri 'none'; form-action 'none'">
      <style>
        :root {
          color-scheme: light dark;
          --ink: #1c1d21;
          --muted: #666862;
          --paper: #fdfcf9;
          --line: #dddfe6;
          --code: #e9ebef;
          --accent: #4263eb;
          font: 15px/1.65 -apple-system, BlinkMacSystemFont, sans-serif;
        }
        @media (prefers-color-scheme: dark) {
          :root { --ink: #f1f1f2; --muted: #a9aaae; --paper: #1c1c1d; --line: #38393e; --code: #303138; --accent: #91a7ff; }
        }
        html, body { height: 100%; margin: 0; background: var(--paper); color: var(--ink); }
        #note {
          min-height: 100%;
          padding: 2px 0 12px;
          box-sizing: border-box;
          overflow-wrap: anywhere;
          white-space: pre-wrap;
          outline: none;
        }
        #note:empty::before { content: attr(data-placeholder); color: var(--muted); opacity: .72; pointer-events: none; }
        #note > :first-child { margin-top: 0; }
        \#(documentStyles)
        #note[data-memo] > p:first-child:has(> br:only-child):not(:has(+ *))::before {
          content: "标题";
          display: inline-block;
          width: 0;
          white-space: nowrap;
          color: var(--muted);
          pointer-events: none;
        }
        #note > :last-child { margin-bottom: 0; }
        p { margin: 0 0 .65em; }
        h1, h2, h3, h4, h5, h6 { margin: .7em 0 .3em; line-height: 1.3; font-weight: 600; }
        h1 { font-size: 1.25rem; }
        h2 { font-size: 1.15rem; }
        h3 { font-size: 1.08rem; }
        h4, h5, h6 { font-size: 1rem; }
        h5, h6 { color: var(--muted); }
        ul, ol { padding-inline-start: 21px; }
        :is(li, ul, ol) > :is(ul, ol) { margin-block: 0; }
        ul { --bullet: disc; }
        ul[data-level="1"] { --bullet: circle; }
        ul[data-level="2"] { --bullet: square; }
        ul > li { list-style-type: var(--bullet); }
        li::marker { color: var(--accent); }
        a[href] { color: var(--accent); text-decoration: underline; }
        blockquote { margin: .7em 0; padding: 3px 12px; border-left: 3px solid var(--accent); color: var(--muted); }
        blockquote p { margin: .3em 0; }
        pre { overflow: auto; padding: 9px 10px; border-radius: 6px; background: var(--code); white-space: pre; }
        code { border-radius: 4px; background: var(--code); font: .9em ui-monospace, monospace; }
        :not(pre) > code { padding: 1px 4px; }
        hr { border: 0; border-top: 1px solid var(--line); }
        li.markdown-check { list-style: none; }
        li.markdown-check:has(> input:checked):not(:has(ul, ol)) { color: var(--muted); text-decoration: line-through; }
        .markdown-check input { margin: 0 4px 0 0; accent-color: var(--accent); }
        .md-table {
          margin: .6em 0 1em;
          max-width: 100%;
          overflow-x: auto;
          border: 1px solid var(--line);
          border-radius: 8px;
          font: 14px/1.55 -apple-system, BlinkMacSystemFont, sans-serif;
        }
        table { border-spacing: 0; width: 100%; text-align: left; font: inherit; }
        th, td {
          box-sizing: border-box;
          min-width: 6em;
          padding: .52em .78em;
          vertical-align: top;
          overflow-wrap: anywhere;
          white-space: pre-wrap;
          font-variant-numeric: tabular-nums;
        }
        th { background: color-mix(in srgb, var(--ink) 5%, var(--paper)); font-weight: 600; text-align: left; }
        [data-align="right"] { text-align: right; }
        [data-align="center"] { text-align: center; }
        .md-table:empty { display: none; }
        td { border-top: 1px solid var(--line); }
        :is(th, td) + :is(th, td) { border-left: 1px solid var(--line); }
        tr:hover > td { background: color-mix(in srgb, var(--accent) 4%, transparent); }
        .md-image { display: inline-block; max-width: 100%; cursor: pointer; color: var(--accent); }
        .md-image img { max-width: 100%; height: auto; border-radius: 6px; vertical-align: middle; }
        #raw {
          width: 100%; height: 100%; resize: none; border: 0; box-sizing: border-box;
          outline: none; background: var(--paper); color: var(--ink);
          padding: 3px 2px 36px; font: 14px/1.65 ui-monospace, monospace; tab-size: 4;
        }
        #preview {
          position: fixed; right: 12px; bottom: 5px; padding: 4px 9px; border-radius: 7px;
          border: 1px solid var(--line); color: var(--accent); background: var(--paper);
          font: 12px -apple-system, sans-serif; cursor: pointer;
        }
      </style>
    </head>
    <body>
    <div id="note" contenteditable="true" role="textbox" aria-label="正文" aria-multiline="true" data-placeholder="输入正文…"></div>
    <textarea id="raw" hidden spellcheck="false" autocorrect="off" aria-label="Markdown 源码"></textarea>
    <button type="button" id="preview" hidden title="切换 Markdown 源码与排版（⇧⌘M）">返回排版</button>
    <script>
    \#(bundledScript("markdown-it.min"))
    </script>
    <script>
    \#(bundledScript("MarkdownDocument"))
    </script>
    <script>
    const noteInput = document.getElementById("note");
    const rawInput = document.getElementById("raw");
    const previewButton = document.getElementById("preview");
    let initialSource = "";
    let initialMarkup = "";
    let published = "";

    function currentNoteSelection() {
      const selection = window.getSelection();
      return selection?.rangeCount && noteInput.contains(selection.anchorNode) && noteInput.contains(selection.focusNode)
        ? selection : null;
    }

    function closestListItem(node) {
      return (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement)?.closest("li");
    }

    // WebKit treats the checkbox and its separator as two separate stops.
    // Use native edits so the whole operation participates in undo/redo.
    let editingCheck = false;
    function emptyChecklistRow(row) {
      return /^[ \u00a0]?$/.test(row.textContent) &&
        !row.querySelector("ul,ol,pre,table,img,.md-image,a,hr,br[data-hard],input:not(:first-child)");
    }

    function continueChecklist() {
      const cursor = currentNoteSelection();
      if (!cursor?.isCollapsed || editingCheck || !rawInput.hidden) return false;
      const row = closestListItem(cursor.anchorNode);
      const box = row?.firstChild;
      if (!box?.matches?.("input[type=checkbox]") || elementAt(cursor.anchorNode)?.closest("td,th,pre")) return false;
      if (emptyChecklistRow(row)) return eraseChecklistMarker(true);
      if (cursor.anchorNode === row && !cursor.anchorOffset) return false;
      // Splitting before the first character keeps completion with the original text.
      const prefix = cursor.getRangeAt(0).cloneRange();
      prefix.setStartBefore(box);
      const carry = box.checked && !prefix.toString().trim() &&
        !prefix.cloneContents().querySelector("br,img,.md-image");
      editingCheck = true;
      try {
        if (carry) cursor.collapse(row, 0);
        if (!document.execCommand("insertParagraph")) return false;
        const next = closestListItem(cursor.anchorNode);
        const target = carry ? next?.previousElementSibling : next;
        if (target?.tagName === "LI" && (carry || next !== row) && !target.querySelector(":scope > input")) {
          if (carry) cursor.collapse(target, 0);
          const fragment = document.createDocumentFragment();
          fragment.append(noteCheckbox(), " ");
          insertNoteMarkup(fragment);
        }
      } finally {
        editingCheck = false;
        listLevels(noteInput);
      }
      publishMarkdown();
      rememberCursor();
      return true;
    }

    function eraseChecklistMarker(exitList = false) {
      const selection = currentNoteSelection();
      if (!selection || editingCheck || !rawInput.hidden) return false;
      const range = selection.getRangeAt(0);
      const row = closestListItem(range.startContainer);
      if (!row || !row.contains(range.endContainer) || !listTag(row.parentElement)) return false;
      const box = row.firstChild;
      if (!box?.matches?.("input[type=checkbox]")) return false;
      const blank = emptyChecklistRow(row);
      const marker = document.createRange();
      marker.selectNodeContents(row);
      if (!blank) {
        const next = box.nextSibling;
        const hasSpace = next?.nodeType === Node.TEXT_NODE && /^[ \u00a0]/.test(next.data);
        if (hasSpace) marker.setEnd(next, 1);
        else marker.setEndAfter(box);
        // Never swallow a letter, a text selection or a second paragraph.
        if (range.collapsed) {
          if (range.startContainer === row && range.startOffset === 0) return false;
          // Parsed Markdown may keep the separator in its own text node.
          const body = hasSpace && next.length === 1 ? next.nextSibling : next;
          const atBodyStart = (!hasSpace || next.length === 1) &&
            range.startContainer === body && range.startOffset === 0;
          if (!atBodyStart && !marker.isPointInRange(range.startContainer, range.startOffset)) return false;
        } else if (!range.intersectsNode(box) || !marker.isPointInRange(range.endContainer, range.endOffset)) {
          return false;
        }
      }
      editingCheck = true;
      try {
        box.defaultChecked = box.checked;
        box.removeAttribute("contenteditable");
        selection.removeAllRanges();
        selection.addRange(marker);
        // Replacing an entire empty item with a caret stop avoids WebKit
        // expanding a deletion into the preceding block (notably an HR).
        if (blank) document.execCommand("insertHTML", false, "<br>");
        else document.execCommand("delete");
        if (blank && !box.isConnected && row.isConnected && selection.isCollapsed &&
            row.contains(selection.anchorNode) && !row.textContent && !row.querySelector("input")) {
          const list = row.parentElement;
          if (exitList) {
            document.execCommand("insertParagraph");
          } else if (!row.previousElementSibling && !listTag(list.parentElement)) {
            document.execCommand(list.tagName === "OL" ? "insertOrderedList" : "insertUnorderedList");
          } else {
            document.execCommand("delete");
          }
        }
      } finally {
        editingCheck = false;
        listLevels(noteInput);
      }
      publishMarkdown();
      rememberCursor();
      return true;
    }

    function noteTextOffset(node, offset) {
      const range = document.createRange();
      range.selectNodeContents(noteInput);
      range.setEnd(node, offset);
      return range.toString().length;
    }

    function noteTextPoint(offset, preferNext = false) {
      const walker = document.createTreeWalker(noteInput, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const text = walker.currentNode;
        if (offset < text.length || (offset === text.length && !preferNext)) return [text, offset];
        offset -= text.length;
      }
      return [noteInput, noteInput.childNodes.length];
    }

    function changeListIndent(selection, outdent) {
      const range = selection.getRangeAt(0);
      const first = closestListItem(range.startContainer);
      const last = closestListItem(range.endContainer);
      const list = first?.parentElement;
      if (!listTag(list) || list !== last?.parentElement) return false;
      let previous = first.previousElementSibling;
      while (previous && listTag(previous)) previous = previous.previousElementSibling;
      if (outdent ? !listTag(list.parentElement) : previous?.tagName !== "LI") return true;
      let tail = last;
      while (listTag(tail.nextElementSibling)) tail = tail.nextElementSibling;
      let cursor;
      if (!outdent && tail !== last) {
        cursor = [
          [noteTextOffset(selection.anchorNode, selection.anchorOffset), selection.anchorOffset === 0],
          [noteTextOffset(selection.focusNode, selection.focusOffset), selection.focusOffset === 0]
        ];
        // Include the current row's children when indenting an entire branch.
        const branch = range.cloneRange();
        branch.setEndAfter(tail);
        selection.removeAllRanges();
        selection.addRange(branch);
      }
      // Allow WebKit to move the entire checklist item in a single native undo step.
      for (const checkbox of list.querySelectorAll("input[type='checkbox']")) {
        checkbox.defaultChecked = checkbox.checked;
        checkbox.removeAttribute("contenteditable");
      }
      try {
        document.execCommand(outdent ? "outdent" : "indent");
      } finally {
        listLevels(noteInput);
      }
      if (cursor) selection.setBaseAndExtent(...noteTextPoint(...cursor[0]), ...noteTextPoint(...cursor[1]));
      return true;
    }

    function insertNoteMarkup(fragment) {
      const holder = document.createElement("div");
      holder.append(fragment);
      document.execCommand("insertHTML", false, holder.innerHTML);
      listLevels(noteInput);
    }

    function applyNoteShortcut(fence = false) {
      const selection = currentNoteSelection();
      const anchor = selection?.anchorNode;
      if (!selection?.isCollapsed || anchor?.nodeType !== 3) return false;
      if (anchor.parentElement.closest("pre,code")) return false;
      const prefix = anchor.data.slice(0, selection.anchorOffset);
      const block = anchor.parentElement.closest("p,div");
      const listItem = anchor.parentElement.closest("li");
      const atStart = block && !anchor.parentElement.closest("td,th") &&
        (block === noteInput || noteInput.contains(block)) && block.textContent === prefix;
      const marker = atStart && (fence ? prefix.match(/^(\x60{3})$/) : prefix.match(/^(#{1,6}|[-+*]|\d+[.)]|>)[ \u00a0]$/));
      const todo = !fence && listItem && listItem.textContent === prefix && !listItem.matches(".markdown-check") &&
        prefix.match(/^\[([ xX])\][ \u00a0]$/);
      const token = fence ? null : prefix.match(/(?:\*\*[^*\n]+\*\*|~~[^~\n]+~~|\x60[^\x60\n]+\x60|(?<!\*)\*[^*\n]+\*|\[[^[\]\n]+\]\(https?:\/\/[^\s)]+\))$/);
      if (!marker && !todo && !token) return false;
      const range = document.createRange();
      range.setStart(anchor, selection.anchorOffset - (marker?.[0] ?? todo?.[0] ?? token[0]).length);
      range.setEnd(anchor, selection.anchorOffset);
      selection.removeAllRanges();
      selection.addRange(range);
      if (todo) {
        const fragment = document.createDocumentFragment();
        fragment.append(noteCheckbox(todo[1] !== " "), "\u00a0");
        listItem.classList.add("markdown-check");
        insertNoteMarkup(fragment);
      } else if (marker) {
        const symbol = marker[1];
        document.execCommand("delete");
        if (symbol.startsWith("#")) document.execCommand("formatBlock", false, "h" + symbol.length);
        else if (symbol === ">") document.execCommand("formatBlock", false, "blockquote");
        else if (fence) document.execCommand("formatBlock", false, "pre");
        else document.execCommand(/^\d/.test(symbol) ? "insertOrderedList" : "insertUnorderedList");
      } else {
        insertNoteMarkup(markdownInline(token[0]));
      }
      return true;
    }


    function setMarkdown(source, isMemo, scroll) {
      menuCell = null;
      initialSource = source;
      published = source;
      noteInput.toggleAttribute("data-memo", isMemo);
      noteInput.setAttribute("aria-label", isMemo ? "笔记标题和正文" : "正文");
      if (!rawInput.hidden) { setSourceValue(source); return; }
      try {
        noteInput.replaceChildren(renderMarkdown(source, isMemo, true));
      } catch {
        // Preserve the entire original even if parsing a malformed document fails.
        showSource(source);
        return;
      }
      if (isMemo && !noteInput.hasChildNodes()) {
        const title = document.createElement("p");
        title.append(document.createElement("br"));
        noteInput.append(title);
      }
      listLevels(noteInput);
      initialMarkup = markdownFromEditor(noteInput);
      if (scroll >= 0) window.scrollTo(0, scroll);
    }

    let formattedScroll = 0;
    let rawOriginal = "";
    function setSourceValue(source) {
      rawOriginal = source;
      rawInput.value = source;
    }
    function showSource(source) {
      formattedScroll = window.scrollY;
      setSourceValue(source);
      rawInput.hidden = previewButton.hidden = false;
      noteInput.hidden = true;
    }

    function toggleSource() {
      if (composing.active) return;
      if (rawInput.hidden) {
        const fraction = window.scrollY / Math.max(1, document.documentElement.scrollHeight - innerHeight);
        showSource(currentMarkdown());
        rawInput.focus({preventScroll: true});
        rawInput.scrollTop = fraction * (rawInput.scrollHeight - rawInput.clientHeight);
      } else {
        const current = currentMarkdown();
        publishMarkdown();
        rawInput.hidden = previewButton.hidden = true;
        noteInput.hidden = false;
        setMarkdown(current, noteInput.hasAttribute("data-memo"), formattedScroll);
        (rawInput.hidden ? noteInput : rawInput).focus({preventScroll: true});
      }
    }
    previewButton.addEventListener("click", toggleSource);

    function applyMemoFormat(format) {
      if (format === "source") { toggleSource(); return; }
      if (format.startsWith("table.")) { editTable(format.slice(6)); return; }
      if (format.startsWith("menu.")) { editMenuTable(format.slice(5)); return; }
      if (!rawInput.hidden) toggleSource();
      noteInput.focus({preventScroll: true});
      const selection = currentNoteSelection();
      if (!selection) restoreCursor({});
      const blocks = {title: "h1", heading: "h2", body: "p"};
      if (format === "table") {
        const cell = elementAt(currentNoteSelection()?.anchorNode)?.closest("td,th");
        if (cell) editTable("addRow", cell);
        else insertTable(renderMarkdown("| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n| | | |"));
      } else if (Object.hasOwn(blocks, format)) {
        document.execCommand("formatBlock", false, blocks[format]);
      } else if (format === "bold" || format === "italic") {
        document.execCommand(format);
      } else if (format === "bullets" || format === "ordered") {
        document.execCommand(format === "ordered" ? "insertOrderedList" : "insertUnorderedList");
      } else if (format === "indent" || format === "outdent") {
        const cursor = currentNoteSelection();
        if (cursor) changeListIndent(cursor, format === "outdent");
      } else if (format === "checklist") {
        const cursor = currentNoteSelection();
        const start = cursor?.rangeCount && cursor.getRangeAt(0).startContainer;
        const existing = start && closestListItem(start);
        if (!existing) document.execCommand("insertUnorderedList");
        const current = currentNoteSelection();
        const row = existing ?? (current && closestListItem(current.anchorNode));
        if (current && row && !row.querySelector(":scope > input[type='checkbox']")) {
          const range = document.createRange();
          range.selectNodeContents(row);
          range.collapse(true);
          current.removeAllRanges();
          current.addRange(range);
          const content = document.createDocumentFragment();
          content.append(noteCheckbox(), " ");
          insertNoteMarkup(content);
          row.classList.add("markdown-check");
        }
      }
      listLevels(noteInput);
      publishMarkdown();
      rememberCursor();
    }

    function currentMarkdown() {
      // A textarea canonicalizes CRLF even when the user has not made an edit.
      if (!rawInput.hidden) return rawInput.value === rawOriginal.replace(/\r\n?/g, "\n") ? rawOriginal : rawInput.value;
      const markup = markdownFromEditor(noteInput);
      return markup === initialMarkup ? initialSource : markup;
    }

    function publishMarkdown() {
      const source = currentMarkdown();
      if (source === published) return;
      published = source;
      window.webkit.messageHandlers.taskMarkdown.postMessage(source);
    }

    function rememberCursor() {
      if (window.phoneMarkdown) return;
      const selection = currentNoteSelection();
      if (!selection) return;
      const node = selection.focusNode;
      const offset = selection.focusOffset;
      const path = [];
      for (let child = node; child !== noteInput; child = child.parentNode) {
        path.unshift(Array.prototype.indexOf.call(child.parentNode.childNodes, child));
      }
      window.webkit.messageHandlers.taskMarkdown.postMessage({
        action: "position", path, offset, absolute: noteTextOffset(node, offset), scroll: window.scrollY
      });
    }

    function restoreCursor(saved) {
      if (!rawInput.hidden) { rawInput.focus(); return; }
      noteInput.focus({preventScroll: true});
      const range = document.createRange();
      range.selectNodeContents(noteInput);
      if (noteInput.hasAttribute("data-memo") && noteInput.firstElementChild?.matches("p") && !noteInput.textContent) {
        range.setStart(noteInput.firstElementChild, 0);
      }
      range.collapse(noteInput.hasAttribute("data-memo") && !noteInput.textContent);
      if (Array.isArray(saved.path)) {
        let node = noteInput;
        for (const index of saved.path) node = node?.childNodes[index];
        const length = node?.nodeType === Node.TEXT_NODE ? node.length : node?.childNodes.length;
        if (node && saved.offset >= 0 && saved.offset <= length) {
          range.setStart(node, saved.offset);
        } else {
          range.setStart(...noteTextPoint(Math.max(0, saved.absolute || 0)));
        }
        range.collapse(true);
      }
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      if (Number.isFinite(saved.scroll)) window.scrollTo(0, saved.scroll);
      else selection.focusNode?.parentElement?.scrollIntoView({block: "nearest"});
    }

    let composing = { active: false };
    for (const editor of [noteInput, rawInput]) {
      editor.addEventListener("compositionstart", () => { composing.active = true; });
      editor.addEventListener("compositionend", () => { composing.active = false; publishMarkdown(); });
      editor.addEventListener("focus", () => {
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "focus", focused: true});
      });
      editor.addEventListener("blur", () => {
        publishMarkdown();
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "focus", focused: false});
      });
    }

    function finishEditing() {
      rememberCursor();
      if (composing.active) document.activeElement.blur();
      return currentMarkdown();
    }

    document.addEventListener("selectionchange", rememberCursor);
    noteInput.addEventListener("contextmenu", event => {
      const cell = event.target.closest("td,th");
      if (!cell || composing.active) return;
      event.preventDefault();
      requestTableMenu(cell);
    });
    noteInput.addEventListener("beforeinput", event => {
      if (!event.cancelable || event.defaultPrevented || event.isComposing || composing.active || editingCheck) return;
      if (event.inputType === "insertParagraph" && continueChecklist()) event.preventDefault();
      if (event.inputType === "deleteContentBackward" && (eraseBlankTable() || eraseChecklistMarker())) event.preventDefault();
    });
    window.addEventListener("scroll", () => {
      if (!rawInput.hidden || window.phoneMarkdown) return;
      if (noteInput.hasAttribute("data-memo") && !currentNoteSelection()) {
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "scroll", scroll: window.scrollY});
      } else {
        rememberCursor();
      }
    }, {passive: true});

    document.execCommand("defaultParagraphSeparator", false, "p");
    document.execCommand("styleWithCSS", false, false);
    noteInput.addEventListener("input", event => {
      if (event.isComposing || editingCheck) return;
      if (event.inputType === "insertText") applyNoteShortcut();
      if (["insertParagraph", "historyUndo", "historyRedo"].includes(event.inputType)) listLevels(noteInput);
      publishMarkdown();
    });
    noteInput.addEventListener("change", publishMarkdown);
    rawInput.addEventListener("input", event => {
      if (!event.isComposing) publishMarkdown();
    });
    document.addEventListener("keydown", event => {
      if (event.isComposing) return;
      const key = event.key.toLowerCase();
      if (key === "m" && event.metaKey && event.shiftKey && !event.ctrlKey && !event.altKey) {
        event.preventDefault();
        toggleSource();
        return;
      }
      if ((!event.metaKey && key === "escape") || (event.metaKey && key === "s" && !event.shiftKey && !event.altKey && !event.ctrlKey)) {
        event.preventDefault();
        rememberCursor();
        publishMarkdown();
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: key === "s" ? "save" : "close"});
        return;
      }
      if (!rawInput.hidden) return;
      if (key === "backspace" && !event.metaKey && !event.altKey && !event.ctrlKey &&
          !event.shiftKey && !composing.active && !event.defaultPrevented &&
          (eraseBlankTable() || eraseChecklistMarker())) {
        event.preventDefault();
        return;
      }
      const selection = currentNoteSelection();
      if (((key === "tab" || key === "enter") && tableKey(event, selection)) ||
          (key === "tab" && !event.metaKey && !event.ctrlKey && !event.altKey &&
           selection && changeListIndent(selection, event.shiftKey))) {
        event.preventDefault();
        publishMarkdown();
        return;
      }
      if (event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && (key === "b" || key === "i")) {
        event.preventDefault();
        document.execCommand(key === "b" ? "bold" : "italic", false);
        publishMarkdown();
        return;
      }
      if (!event.metaKey && !event.ctrlKey && !event.shiftKey &&
          event.key === "Enter" && applyNoteShortcut(true)) {
        event.preventDefault();
        publishMarkdown();
      }
    });
    // WebKit otherwise flattens copied tables into tab-delimited paragraphs.
    noteInput.addEventListener("copy", event => {
      const selection = currentNoteSelection();
      if (!selection || selection.isCollapsed || !event.clipboardData || !noteInput.querySelector("table")) return;
      const range = selection.getRangeAt(0);
      const fragment = range.cloneContents();
      if (!fragment.querySelector("table")) return;
      const entireNote = range.toString() === noteInput.textContent;
      const markdown = entireNote ? currentMarkdown() : markdownFromEditor(fragment);
      if (!markdown) return;
      const holder = document.createElement("div");
      holder.append(fragment);
      event.clipboardData.setData("text/html", holder.innerHTML);
      event.clipboardData.setData("text/plain", markdown);
      event.preventDefault();
    });
    // Keep an ordinary phone paste in the keyboard's own editing transaction.
    // A clipboard may also contain rich content, even when it looks like text.
    // Never let WebKit import that markup into the note.
    function plainPhonePaste(text, blocks) {
      if (!window.phoneMarkdown || /[\r\n]/.test(text) || blocks?.childNodes.length !== 1) return false;
      const p = blocks.firstChild;
      return p.nodeName === "P" && !p.childElementCount && p.textContent === text;
    }
    noteInput.addEventListener("paste", event => {
      if (!window.phoneMarkdown && event.isTrusted && event.clipboardData?.files.length) {
        event.preventDefault();
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "paste"});
        return;
      }
      const text = event.clipboardData?.getData("text/plain") ?? "";
      if (!text) { event.preventDefault(); return; }
      const selection = currentNoteSelection();
      const target = elementAt(selection?.anchorNode);
      const inside = selector => {
        const start = target?.closest(selector);
        return start && start === elementAt(selection?.focusNode)?.closest(selector);
      };
      const code = inside("pre,code"), cell = !code && inside("td,th");
      let blocks;
      if (!code && !cell) {
        const empty = !noteInput.textContent && !noteInput.querySelector("table,hr,pre,li");
        try { blocks = renderMarkdown(text, noteInput.hasAttribute("data-memo") && empty); }
        catch { /* Retain pasted text verbatim if parsing fails. */ }
        if (plainPhonePaste(text, blocks) && event.isTrusted && !composing.active && selection?.isCollapsed &&
            event.clipboardData.types.length === 1 && event.clipboardData.types[0] === "text/plain" &&
            !event.clipboardData.files.length) {
          return; // The native insertFromPaste input event publishes the edit.
        }
      }
      event.preventDefault();
      // Rich clipboard items use the existing sanitized markup transaction.
      // Using insertText for them can merge Undo with a preceding deletion.
      if (cell) insertNoteMarkup(markdownInline(text));
      else if (!blocks?.childNodes.length) document.execCommand("insertText", false, text);
      else if (!/[\r\n]/.test(text) && blocks.firstChild?.matches("p")) insertNoteMarkup(markdownInline(text));
      else insertNoteMarkup(blocks);
      publishMarkdown();
    });
    noteInput.addEventListener("dragover", event => {
      if (event.dataTransfer?.types.includes("Files")) event.preventDefault();
    });
    noteInput.addEventListener("drop", event => {
      event.preventDefault();
      if (event.isTrusted && event.dataTransfer?.files.length) {
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "drop"});
      }
    });
    noteInput.addEventListener("click", event => {
      const image = event.target.closest(".md-image");
      if (image && event.isTrusted && event.button === 0) {
        event.preventDefault();
        revealImage(image);
        return;
      }
      const link = event.target.closest("a[href]");
      if (!link) return;
      event.preventDefault();
      if (event.isTrusted && (event.metaKey || window.phoneMarkdown) && event.button === 0) {
        window.webkit.messageHandlers.taskMarkdown.postMessage({action: "openLink", url: link.href});
      }
    });
    </script>
    </body>
    </html>
    """#
}
