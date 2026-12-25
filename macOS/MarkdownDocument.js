// This script is shipped inside the app. Only parser tokens pass into the
// editable DOM. Never interpret a note, clipboard payload or token as HTML.
const md = window.markdownit({html: false, linkify: true, maxNesting: 100});
md.inline.ruler.before("html_inline", "explicit_break", (state, silent) => {
  if (state.src[state.pos] !== "<") return false;
  const match = /^<br\s*\/?>/i.exec(state.src.slice(state.pos, state.pos + 16));
  if (!match) return false;
  if (!silent) state.push("hardbreak", "br", 0);
  state.pos += match[0].length;
  return true;
});

const sourceBlocks = new WeakMap();
let referenceDefinitions = "";
const listTag = node => /^(UL|OL)$/.test(node?.tagName);

function webLink(value) {
  try {
    if (/^suishou-journal:\/\/day\/\d{4}-\d{2}-\d{2}$/.test(value)) return value;
    const url = new URL(value);
    return (["https:", "http:"].includes(url.protocol) && url.hostname && !url.username && !url.password) ? url.href : "";
  } catch {
    return "";
  }
}

function noteCheckbox(checked = false) {
  const checkbox = document.createElement("input");
  checkbox.type = "checkbox";
  checkbox.defaultChecked = checkbox.checked = checked;
  checkbox.setAttribute("contenteditable", "false");
  checkbox.setAttribute("aria-label", "标记待办完成");
  return checkbox;
}

function listLevels(root) {
  for (const list of root.querySelectorAll("ul,ol")) {
    const outer = list.parentElement?.closest("ul,ol");
    list.dataset.level = outer ? (Number(outer.dataset.level) + 1) % 3 : 0;
  }
  for (const row of root.querySelectorAll("li.markdown-check,li:has(> input[type='checkbox'])")) {
    const checkbox = row.querySelector(":scope > input[type='checkbox']");
    row.classList.toggle("markdown-check", !!checkbox);
    checkbox?.setAttribute("contenteditable", "false");
  }
}

function inlineTokens(tokens, row) {
  const fragment = document.createDocumentFragment();
  let parent = fragment;
  for (const [index, token] of tokens.entries()) {
    if (token.nesting === -1) {
      parent = parent.parentNode;
    } else if (token.nesting === 1) {
      const tag = {em: "em", strong: "strong", s: "del", a: "a"}[token.tag] || "span";
      const element = document.createElement(tag === "a" && !webLink(token.attrGet("href")) ? "span" : tag);
      if (tag === "a") {
        const destination = token.attrGet("href");
        const href = webLink(destination);
        if (href) {
          element.href = href;
          element.rel = "noopener noreferrer";
        }
        element.dataset.destination = destination;
        if (token.attrGet("title")) element.title = token.attrGet("title");
        if (token.info === "auto") element.dataset.auto = token.markup;
      }
      parent.append(element);
      parent = element;
    } else if (token.type === "hardbreak") {
      const br = document.createElement("br");
      br.dataset.hard = "";
      parent.append(br);
    } else if (token.type === "softbreak") {
      parent.append("\n");
    } else if (token.type === "code_inline") {
      const code = document.createElement("code");
      code.textContent = token.content;
      parent.append(code);
    } else if (token.type === "image") {
      // Keep URLs dormant until an explicit click, including in pasted data.
      const image = document.createElement("span");
      image.className = "md-image";
      image.contentEditable = "false";
      image.dataset.destination = token.attrGet("src");
      image.dataset.alt = token.content;
      image.dataset.caption = token.attrGet("title") || "";
      image.textContent = "▧ " + (token.content || "图片");
      if (webLink(image.dataset.destination).startsWith("https:")) {
        image.title = "点按加载图片 · " + new URL(image.dataset.destination).hostname;
        image.setAttribute("role", "button");
      } else {
        image.title = "图片地址 · " + image.dataset.destination;
      }
      parent.append(image);
    } else {
      let text = token.content;
      if (index === 0 && row) {
        const marker = text.match(/^\[([ xX])\](?:[ \t]+|$)/);
        if (marker) {
          row.classList.add("markdown-check");
          row.prepend(noteCheckbox(marker[1] !== " "), " ");
          text = text.slice(marker[0].length);
        }
      }
      if (text) parent.append(text);
    }
  }
  return fragment;
}

function markdownInline(text, env = {}) {
  return inlineTokens(md.parseInline(text, env)[0].children);
}

function revealImage(element) {
  const url = webLink(element.dataset.destination);
  if (!url.startsWith("https:") || element.querySelector("img")) return;
  const label = element.textContent;
  const image = document.createElement("img");
  image.referrerPolicy = "no-referrer";
  image.alt = element.dataset.alt;
  image.onerror = () => { element.textContent = label + "（加载失败）"; };
  element.replaceChildren(image);
  image.src = url;
}

function renderMarkdown(text, firstLineIsTitle = false, remember = false) {
  const fragment = document.createDocumentFragment();
  const source = text.replace(/\r\n?/g, "\n");
  const lines = source.split("\n");
  const env = {};
  const tokens = md.parse(source, env);
  let lastLine = 0;
  const definitions = [];
  const rememberBlock = (element, [from, to]) => {
    if (!remember) return;
    const skipped = lines.slice(lastLine, from).join("\n").trim();
    if (skipped) definitions.push(skipped);
    lastLine = to;
    sourceBlocks.set(element, {raw: lines.slice(from, to).join("\n").trimEnd()});
  };

  let parent = fragment;
  for (let i = 0; i < tokens.length; ++i) {
    const token = tokens[i];
    if (token.hidden) continue; // Tight list paragraphs are inline in WebKit.
    if (token.nesting === -1) {
      if (parent.matches("td, th, li") && !parent.hasChildNodes()) parent.append(document.createElement("br"));
      // WebKit's indent/outdent commands expect sublists as siblings of the parent item.
      if (parent.matches("li")) {
        // In loose lists the marker was moved out of the first paragraph.
        // An empty wrapper would leave an invisible second line on deletion.
        if (parent.classList.contains("markdown-check")) parent.querySelector(":scope > p:empty")?.remove();
        while (listTag(parent.lastChild)) parent.after(parent.lastChild);
      }
      parent = parent.parentNode;
      if (token.type === "table_close") parent = parent.parentNode;
      continue;
    }
    if (token.type === "inline") {
      let row = parent;
      if (row.tagName === "P" && !row.previousSibling) row = row.parentNode;
      const task = row.tagName === "LI" && /^\[[ xX]\](?:[ \t]|$)/.test(token.content);
      parent.append(inlineTokens(token.children, task ? row : null));
      continue;
    }
    // Split plain memo titles only after parsing, so a table, setext heading
    // or fenced block at the very beginning retains its full structure.
    if (firstLineIsTitle && !fragment.firstChild && token.type === "paragraph_open" &&
        token.map[1] > token.map[0] + 1) {
      const [start, end] = token.map;
      const title = document.createElement("p");
      const body = document.createElement("p");
      title.append(markdownInline(lines[start], env));
      body.append(markdownInline(lines.slice(start + 1, end).join("\n"), env));
      fragment.append(title, body);
      rememberBlock(title, [start, start + 1]);
      rememberBlock(body, [start + 1, end]);
      i += 2;
      continue;
    }
    let element;
    if (token.type === "fence" || token.type === "code_block") {
      element = document.createElement("pre");
      const code = document.createElement("code");
      if (token.info) code.dataset.language = token.info.trim();
      code.textContent = token.content.replace(/\n$/, "");
      element.append(code);
    } else {
      element = document.createElement(token.tag);
      if (token.tag === "ol" && token.attrGet("start")) element.start = Number(token.attrGet("start"));
      if (token.tag === "th") element.scope = "col";
      if (token.tag === "td" || token.tag === "th") {
        const alignment = /^text-align:(left|right|center)$/.exec(token.attrGet("style"));
        if (alignment) element.dataset.align = alignment[1];
      }
    }
    let container = element;
    if (token.tag === "table") {
      container = document.createElement("div");
      container.className = "md-table";
      container.append(element);
    }
    if (parent === fragment && token.map) {
      // Two newlines separate Markdown paragraphs. Each additional one is a visible empty row.
      if (remember && lastLine && element.tagName === "P" && fragment.lastChild?.tagName === "P") {
        for (let n = lastLine + 1; n < token.map[0] && !lines[n].trim(); ++n) {
          const blank = document.createElement("p");
          blank.append(document.createElement("br"));
          fragment.append(blank);
        }
      }
      rememberBlock(container, token.map);
    }
    parent.append(container);
    if (token.nesting === 1) parent = element;
  }
  if (remember) {
    const rest = lines.slice(lastLine).join("\n").trim();
    if (rest) definitions.push(rest);
    referenceDefinitions = definitions.join("\n\n");
  }
  return fragment;
}

function markdownFromEditor(root) {
  const blockTags = /^(?:DIV|P|H[1-6]|UL|OL|BLOCKQUOTE|PRE|HR|TABLE)$/;
  const escape = value => value.replace(/\u00a0/g, " ").replace(/([\\\x60*_[\]~])/g, "\\$1")
    .replace(/&(?=#?\w+;)/g, "&amp;").replace(/<(?=br\s*\/?>)/gi, "\\<");
  const plainLine = value => value
    .replace(/^([ \t]*)([#>]|[+-](?=[ \t])|---+ *$|=+ *$)/gm, "$1\\$2")
    .replace(/^([ \t]*\d+)([.)])(?=[ \t])/gm, "$1\\$2");
  function linkTarget(value, title) {
    const address = value.replace(/([\\()])/g, "\\$1");
    return address + (title ? ' "' + title.replace(/(["\\])/g, "\\$1") + '"' : "");
  }
  function inline(node) {
    if (node.nodeType === 3) return escape(node.data);
    if (node.tagName === "BR") return node.hasAttribute("data-hard") ? "  \n" : "\n";
    if (node.tagName === "INPUT") return "";
    if (node.classList?.contains("md-image")) {
      return "![" + node.dataset.alt + "](" + linkTarget(node.dataset.destination, node.dataset.caption) + ")";
    }
    if (node.tagName === "CODE") {
      const text = node.textContent;
      const ticks = "\x60".repeat(1 + Math.max(0, ...Array.from(text.matchAll(/\x60+/g), match => match[0].length)));
      const pad = /^\x60|\x60$/.test(text) || (/^ .* $/.test(text) && text.trim()) ? " " : "";
      return text ? ticks + pad + text + pad + ticks : "";
    }
    const text = Array.from(node.childNodes, inline).join("");
    const markers = { B: "**", STRONG: "**", I: "*", EM: "*", S: "~~", STRIKE: "~~", DEL: "~~" };
    if (node.tagName === "A" || node.hasAttribute?.("data-destination")) {
      const href = node.dataset.destination ?? webLink(node.getAttribute("href"));
      if (node.dataset.auto === "linkify" && href === node.textContent) return href;
      return href ? "[" + (text || href) + "](" + linkTarget(href, node.title) + ")" : text;
    }
    const marker = markers[node.tagName];
    if (!marker || !text.trim()) return text;
    const [_, before, middle, after] = text.match(/^(\s*)([\s\S]*?\S)(\s*)$/);
    return before + marker + middle + marker + after;
  }
  function tableMarkdown(table) {
    const rows = Array.from(table.rows);
    if (!rows.length) return "";
    const columns = Math.max(...rows.map(row => row.cells.length));
    const line = values => "| " + values.join(" | ") + " |";
    const alignments = {left: ":---", right: "---:", center: ":---:"};
    const rule = Array.from({length: columns}, (_, index) =>
      alignments[rows[0].cells[index]?.dataset.align] || "---");
    const output = rows.map(row => line(Array.from({length: columns}, (_, index) => {
      const cell = row.cells[index];
      if (!cell) return "";
      // A lone BR is WebKit's caret placeholder. Real line breaks must
      // stay within this row, even after pasting several lines into a cell.
      return Array.from(cell.childNodes, child => {
        const value = inline(child);
        return blockTags.test(child.tagName) && child.previousSibling ? "\n" + value : value;
      }).join("").trim().replace(/ *\n/g, "<br>").replace(/\|/g, "\\|");
    })));
    output.splice(1, 0, line(rule));
    return output.join("\n");
  }
  function blocks(node) {
    const result = [];
    let run = "";
    let blankLines = 0;
    function append(value, nestedList = false) {
      if (!value) return;
      const separation = !result.length ? "" : nestedList && node.tagName === "LI" ? "\n" : "\n\n";
      result.push(separation, "\n".repeat(blankLines), value);
      blankLines = 0;
    }
    for (const child of node.childNodes) {
      if (!blockTags.test(child.tagName)) { run += inline(child); continue; }
      if (run.trim()) append(plainLine(run.trim()));
      run = "";
      const value = block(child);
      if (node === root && result.length && !value && child.matches("p,div:not(.md-table)") &&
          !child.querySelector("img,input,table,ul,ol")) blankLines++;
      const original = sourceBlocks.get(child);
      // Keep the author's exact delimiters, indentation and reference links
      // for every untouched block. Reverting an edit restores its source too.
      if (original && original.canonical === undefined) original.canonical = value;
      append(original?.canonical === value ? original.raw : value, listTag(child));
    }
    if (run.trim()) append(plainLine(run.trim()));
    return result.join("");
  }
  function block(node) {
    if (/^H[1-6]$/.test(node.tagName)) {
      const title = inline(node).trim().replace(/\n+/g, " ");
      return title ? "#".repeat(Number(node.tagName[1])) + " " + title : "";
    }
    if (node.tagName === "TABLE") return tableMarkdown(node);
    if (node.tagName === "PRE") {
      const text = node.innerText ?? node.textContent;
      const info = node.querySelector("code")?.dataset.language ?? "";
      const mark = info.includes("\x60") ? "~" : "\x60";
      const runs = text.matchAll(mark === "~" ? /~+/g : /\x60+/g);
      const fence = mark.repeat(Math.max(2, ...Array.from(runs, item => item[0].length)) + 1);
      return fence + info + "\n" + text + "\n" + fence;
    }
    if (node.tagName === "BLOCKQUOTE") return blocks(node).split("\n").map(line => "> " + line).join("\n");
    if (node.tagName === "HR") return "---";
    if (listTag(node)) {
      const lines = [];
      let number = node.start ?? 1;
      let continuation = "";
      const indented = line => line ? continuation + line : "";
      for (const item of node.children) {
        if (listTag(item)) {
          lines.push(...block(item).split("\n").map(indented));
        } else if (item.tagName === "LI") {
          const todo = item.querySelector(":scope > input[type='checkbox']");
          const prefix = node.tagName === "OL" ? number++ + ". " : "- ";
          const [first, ...rest] = blocks(item).trim().split("\n");
          continuation = " ".repeat(prefix.length);
          lines.push(prefix + (todo ? (todo.checked ? "[x] " : "[ ] ") : "") + first, ...rest.map(indented));
        }
      }
      return lines.join("\n");
    }
    return blocks(node);
  }
  const body = blocks(root);
  return root === noteInput && body && referenceDefinitions ? body + "\n\n" + referenceDefinitions : body;
}

// Keep the caret in the same contenteditable surface, including for tables
// typed by hand. Use insertHTML for structural edits to preserve native undo.
function elementAt(node) {
  return node?.nodeType === Node.ELEMENT_NODE ? node : node?.parentElement;
}

function moveToCell(cell, select = false) {
  if (!cell) return;
  const range = document.createRange();
  range.selectNodeContents(cell);
  if (!select) range.collapse(true);
  getSelection().removeAllRanges();
  getSelection().addRange(range);
  cell.scrollIntoView({block: "nearest", inline: "nearest"});
}

function insertTable(fragment, firstRow = 0, column = 0) {
  const table = fragment.querySelector("table");
  table.dataset.inserting = "";
  insertNoteMarkup(fragment);
  const inserted = noteInput.querySelector("table[data-inserting]");
  if (!inserted) return;
  delete inserted.dataset.inserting;
  moveToCell(inserted.rows[firstRow].cells[column], firstRow === 0);
}

function selectTableNode(node) {
  const range = document.createRange();
  range.selectNode(node);
  getSelection().removeAllRanges();
  getSelection().addRange(range);
}

function emptyRow(body, header, index = -1) {
  const row = body.insertRow(index);
  for (const column of header.cells) {
    const cell = row.insertCell();
    if (column.dataset.align) cell.dataset.align = column.dataset.align;
    cell.append(document.createElement("br"));
  }
  return row;
}

function selectedTableCell() {
  const selection = currentNoteSelection();
  const cell = elementAt(selection?.anchorNode)?.closest("td,th");
  return cell?.contains(selection.focusNode) ? cell : null;
}

// Keep the actual target, not a row number: menus can move focus, and a
// newer document may replace the entire table before the action is chosen.
let menuCell = null;
function requestTableMenu(cell) {
  if (!cell || composing.active || !rawInput.hidden || !noteInput.contains(cell)) return;
  menuCell = cell;
  const rows = cell.closest("table").rows;
  window.webkit.messageHandlers.taskMarkdown.postMessage({
    action:"tableMenu", rows:rows.length, columns:rows[0].cells.length
  });
}

function editTable(action, cell = selectedTableCell()) {
  if (!cell || !noteInput.contains(cell) || composing.active || !rawInput.hidden) return false;
  const table = cell.closest("table");
  if (!table) return false;
  let row = cell.parentElement.rowIndex, column = cell.cellIndex;
  noteInput.focus({preventScroll:true});
  if (action === "deleteTable") {
    selectTableNode(table.closest(".md-table") || table);
    document.execCommand("delete");
  } else {
    const copy = table.cloneNode(true);
    const header = copy.rows[0];
    if (action === "addRow") {
      const body = copy.tBodies[0] || copy.createTBody();
      row = emptyRow(body, header, row).rowIndex;
    } else if (action === "addColumn") {
      for (const line of copy.rows) {
        const next = document.createElement(line === header ? "th" : "td");
        if (line === header) next.scope = "col";
        next.append(document.createElement("br"));
        line.cells[column].after(next);
      }
      column++;
    } else if (action === "deleteRow" && copy.rows.length > 1) {
      // Markdown requires a header. Promote the first data row when needed.
      if (row === 0) {
        for (const title of header.cells) title.replaceChildren(...copy.rows[1].cells[title.cellIndex].childNodes);
      }
      copy.deleteRow(row || 1);
      row = Math.min(row, copy.rows.length - 1);
    } else if (action === "deleteColumn" && header.cells.length > 1) {
      for (const line of copy.rows) line.deleteCell(column);
      column = Math.min(column, header.cells.length - 1);
    } else return false;
    // One WebKit edit keeps native undo/redo and the surrounding prose intact.
    selectTableNode(table);
    const holder = document.createDocumentFragment();
    holder.append(copy);
    insertTable(holder, row, column);
  }
  publishMarkdown();
  rememberCursor();
  return true;
}

function editMenuTable(action) {
  const cell = menuCell;
  menuCell = null;
  return editTable(action, cell);
}

function eraseBlankTable() {
  const selection = currentNoteSelection();
  const first = selectedTableCell();
  if (!first || !selection.isCollapsed || first.cellIndex || first.parentElement.rowIndex) return false;
  const prefix = document.createRange();
  prefix.selectNodeContents(first);
  prefix.setEnd(selection.anchorNode, selection.anchorOffset);
  if (prefix.toString()) return false;
  const table = first.closest("table");
  if (table.querySelector("a,code,img,.md-image,input")) return false;
  for (const cell of table.querySelectorAll("td,th")) {
    const value = cell.textContent.trim();
    if (value && !(cell.tagName === "TH" && value === "列 " + (cell.cellIndex + 1))) return false;
  }
  return editTable("deleteTable", first);
}

function convertTypedTable(selection) {
  if (!selection?.isCollapsed) return false;
  const line = elementAt(selection.anchorNode)?.closest("p, div");
  if (line?.parentNode !== noteInput || !/^[|: \u00a0\t\-–—]+$/.test(line.textContent)) return false;
  let first = line.previousSibling;
  if (!first) return false;
  const range = document.createRange();
  if (first.nodeType === Node.TEXT_NODE) {
    // The first paragraph of a new task can consist of bare text nodes.
    while (first.previousSibling && first.previousSibling.nodeType === Node.TEXT_NODE) first = first.previousSibling;
  } else if (!first.matches("p, div:not(.md-table)")) return false;
  range.setStartBefore(first);
  range.setEndBefore(line);
  const header = range.toString().trim();
  if (!header.includes("|") || header.includes("\n")) return false;
  // macOS smart punctuation can substitute an em dash while typing "---".
  const separator = line.textContent.replace(/\u00a0/g, " ").replace(/[–—]/g, "---");
  const fragment = renderMarkdown(header + "\n" + separator);
  const table = fragment.querySelector("table");
  if (!table || fragment.childNodes.length !== 1) return false;
  emptyRow(table.createTBody(), table.rows[0]);
  range.setEndAfter(line);
  selection.removeAllRanges();
  selection.addRange(range);
  insertTable(fragment, 1);
  return true;
}

function tableKey(event, selection) {
  if (!selection || event.metaKey || event.altKey || event.ctrlKey) return false;
  const cell = elementAt(selection.anchorNode)?.closest("td,th");
  if (!cell) return event.key === "Enter" && !event.shiftKey && convertTypedTable(selection);
  if (elementAt(selection.focusNode)?.closest("td,th") !== cell) return false;
  const table = cell.closest("table");
  const row = cell.parentNode.rowIndex;
  if (event.key === "Tab") {
    const cells = Array.from(table.querySelectorAll("th,td"));
    const index = cells.indexOf(cell) + (event.shiftKey ? -1 : 1);
    if (index === cells.length) editTable("addRow", table.rows[row].cells[0]);
    else if (index >= 0) moveToCell(cells[index]);
    else return false;
    return true;
  }
  if (event.key !== "Enter" || event.shiftKey) return false;
  const next = table.rows[row + 1]?.cells[cell.cellIndex];
  if (next) moveToCell(next);
  else {
    const frame = table.closest(".md-table") || table;
    let paragraph = frame.nextSibling;
    if (!paragraph?.matches?.("p,h1,h2,h3,h4,h5,h6")) {
      paragraph = document.createElement("p");
      paragraph.append(document.createElement("br"));
      frame.after(paragraph);
    }
    moveToCell(paragraph);
  }
  return true;
}
