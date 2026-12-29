import SwiftUI
import WebKit

@MainActor
protocol PhoneEditing: AnyObject {
    func focus()
    func cancelPendingFocus()
    func dismissKeyboard()
    func apply(_ format: String)
    func insertPlainText(_ value: String)
    func flush(_ completion: @escaping (Bool) -> Void)
}

struct PhoneEntryTransfer {
    let selection: NSRange
    let format: String?
}

@MainActor
final class PhoneMarkdownSession: ObservableObject {
    @Published var height: CGFloat = 44
    @Published var focused = false
    @Published fileprivate(set) var isSource = false
    @Published fileprivate(set) var tableActions: [MarkdownTableAction] = []
    @Published var tableMenu: [MarkdownTableAction] = []
    weak var coordinator: (any PhoneEditing)?

    func focus() { coordinator?.focus() }
    func cancelPendingFocus() { coordinator?.cancelPendingFocus() }
    func dismissKeyboard() { coordinator?.dismissKeyboard() }
    func apply(_ format: String) { coordinator?.apply(format) }
    func insertPlainText(_ value: String) { coordinator?.insertPlainText(value) }
    func flush(_ completion: @escaping (Bool) -> Void) {
        guard let coordinator else { completion(true); return }
        coordinator.flush(completion)
    }
}

// Each Markdown editor has its own toolbar and a single editing surface.
private final class PhoneEditorWebView: WKWebView, WKNavigationDelegate {
    // Register the bridge before loading the page. A blank, unattached page
    // has no session and its initial layout messages are intentionally ignored.
    final class Bridge: NSObject, WKScriptMessageHandler {
        weak var target: PhoneMarkdownEditor.Coordinator?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
    let bridge = Bridge()
    private(set) var prepared = false
    var onFirstLayout: (() -> Void)?
    private(set) var hasViewport = false
    private var widthObservation: NSKeyValueObservation?
    private var offsetObservation: NSKeyValueObservation?

    func trackQuickEntryViewport() {
        // WKWebView can report the full sheet width before its scroll view
        // has replaced the narrow content size of the preloaded page.
        widthObservation = scrollView.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue?.width != change.newValue?.width else { return }
            MainActor.assumeIsolated { self?.setNeedsLayout() }
        }
        // WebKit can restore a stale negative offset *after* layout. Ask
        // for another pass rather than writing recursively inside KVO.
        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, change in
            guard let x = change.newValue?.x, x < 0 else { return }
            MainActor.assumeIsolated { self?.setNeedsLayout() }
        }
    }
    override var inputAccessoryView: UIView? { nil }
    var readyForInput: Bool {
        guard let window, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive else { return false }
        return hasViewport && !bounds.isEmpty
    }

    var hasInputFocus: Bool {
        // WebKit can put its content view, rather than the outer view, in the responder chain.
        func focused(_ view: UIView) -> Bool {
            view.isFirstResponder || view.subviews.contains(where: focused)
        }
        return focused(self)
    }

    func requestInput(focusDocument: Bool) {
        _ = becomeFirstResponder()
        if focusDocument { evaluateJavaScript("if (!composing.active) focusPhone()") }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        hasViewport = false
        if window != nil { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, !bounds.isEmpty else { return }
        if widthObservation != nil {
            guard scrollView.contentSize.width >= bounds.width - 1 else { return }
            if scrollView.zoomScale == 1, scrollView.contentOffset.x < 0 {
                scrollView.contentOffset.x = 0
            }
        }
        if !hasViewport {
            hasViewport = true
            onFirstLayout?()
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { prepared = true }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        PhoneMarkdownEditor.discardBlankEditor()
    }
}

/// The same Markdown and editable DOM as the Mac. Record details and notes
/// expand inside the SwiftUI scroll view that also holds their attachments.
@MainActor
struct PhoneMarkdownEditor: UIViewRepresentable {
    @Binding var text: String
    let session: PhoneMarkdownSession
    let isMemo: Bool
    let autoFocus: Bool
    let placeholder: String
    var compact = false
    var externalScroll = false
    var deadlineToken: String?
    var onDeadlineTap: (() -> Void)?
    var onBeginEditing: () -> Void = {}
    var onJournalLink: ((String) -> Void)?
    var entryTransfer: PhoneEntryTransfer?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var scrolls: Bool { (isMemo && !externalScroll) || compact }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // Keep at most one unused page. Never pool an editor that has held text,
    // selections, the undo history, or callbacks from a previous record.
    private static var blankEditor: PhoneEditorWebView?

    static func prepareBlankEditor(inset: CGFloat) {
        guard blankEditor == nil, UIApplication.shared.applicationState == .active else { return }
        // Give the unattached document a useful viewport before its first
        // layout. The live view still checks the actual width on attachment.
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let width = max(0, (window?.bounds.width ?? 0) - 2 * inset)
        let view = newEditor(frame: CGRect(x: 0, y: 0, width: width, height: 44))
        blankEditor = view
        view.navigationDelegate = view
        view.loadHTMLString(MarkdownEditorPage.editorPage, baseURL: nil)
    }

    static func discardBlankEditor() {
        blankEditor?.stopLoading()
        blankEditor = nil
    }

    private static func newEditor(frame: CGRect = .zero) -> PhoneEditorWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.phoneScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = PhoneEditorWebView(frame: frame, configuration: configuration)
        configuration.userContentController.add(view.bridge, name: "taskMarkdown")
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.keyboardDismissMode = .interactive
        return view
    }

    func makeUIView(context: Context) -> WKWebView {
        let spare = compact ? Self.blankEditor : nil
        if compact { Self.blankEditor = nil }
        let view = spare ?? Self.newEditor()
        view.navigationDelegate = context.coordinator
        view.bridge.target = context.coordinator
        view.scrollView.isScrollEnabled = scrolls
        view.accessibilityIdentifier = compact ? "phoneNewRecordText" : isMemo ? "phoneMemoInput" : "phoneDescriptionInput"
        view.accessibilityLabel = isMemo ? "笔记正文" : placeholder
        context.coordinator.webView = view
        session.coordinator = context.coordinator
        if compact { view.trackQuickEntryViewport() }
        view.onFirstLayout = { [weak coordinator = context.coordinator] in coordinator?.focusIfReady() }
        context.coordinator.loaded = view.prepared
        if spare == nil { view.loadHTMLString(MarkdownEditorPage.editorPage, baseURL: nil) }
        else if view.prepared { context.coordinator.update() }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancelPendingFocus()
        coordinator.loaded = false
        coordinator.webView = nil
        (view as? PhoneEditorWebView)?.onFirstLayout = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "taskMarkdown")
        view.navigationDelegate = nil
        if coordinator.parent.session.coordinator === coordinator {
            coordinator.parent.session.coordinator = nil
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, PhoneEditing {
        var parent: PhoneMarkdownEditor
        weak var webView: WKWebView?
        var loaded = false
        private var displayed: String?
        private var highlighted: String?
        private var typeSize: DynamicTypeSize?
        private var focusRequested: Bool
        private var focusRecovery: Task<Void, Never>?
        private var queuedFormat: String?
        private var transfer: PhoneEntryTransfer?
        private var caret: CGFloat?
        private var session: PhoneMarkdownSession { parent.session }

        init(_ parent: PhoneMarkdownEditor) {
            self.parent = parent
            focusRequested = parent.autoFocus
            transfer = parent.entryTransfer
            super.init()
            if parent.compact {
                for name in [UIWindow.didBecomeKeyNotification, UIScene.didActivateNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(windowReady(_:)), name: name, object: nil)
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let initial = !loaded && action.targetFrame?.isMainFrame == true &&
                action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
            decisionHandler(initial ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            session.focused = false
            session.isSource = false
            update()
            if let queuedFormat {
                self.queuedFormat = nil
                apply(queuedFormat)
            } else { focusIfReady() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            focusRecovery?.cancel()
            focusRecovery = nil
            loaded = false
            displayed = nil
            typeSize = nil
            focusRequested = focusRequested || session.focused
            webView.loadHTMLString(MarkdownEditorPage.editorPage, baseURL: nil)
        }

        func update() {
            guard loaded, let webView else { return }
            let value = parent.text
            if typeSize != parent.dynamicTypeSize {
                let replace = displayed != value
                typeSize = parent.dynamicTypeSize
                let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: webView.traitCollection)
                let title = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: webView.traitCollection)
                displayed = value
                highlighted = parent.deadlineToken
                // Apply the native selection and toolbar action once, in the same
                // transaction as the first render (including for a prewarmed page).
                let handoff = transfer
                transfer = nil
                // One initial layout, with the draft and date highlight already in place.
                webView.callAsyncJavaScript("""
                    configurePhone(scrolls, hint, size, compact, titleSize);
                    if (replace) setMarkdown(value, memo, -1);
                    if (start >= 0) resumeQuickEntry(value, start, end, format);
                    if (compact) markDeadline(token);
                    measurePhone();
                    """, arguments: ["scrolls": parent.scrolls, "hint": parent.placeholder, "size": font.pointSize, "titleSize": title.pointSize,
                                     "value": value, "replace": replace, "memo": parent.isMemo,
                                     "start": handoff?.selection.location ?? -1,
                                     "end": handoff.map { NSMaxRange($0.selection) } ?? -1,
                                     "format": handoff?.format ?? "",
                                     "compact": parent.compact, "token": highlighted ?? ""],
                    in: nil, in: .page, completionHandler: nil)
                return
            }
            let replace = displayed != value
            if replace {
                displayed = value
                webView.callAsyncJavaScript("setMarkdown(value, memo, -1); measurePhone()",
                    arguments: ["value": value, "memo": parent.isMemo], in: nil, in: .page, completionHandler: nil)
            }
            if parent.compact && (replace || highlighted != parent.deadlineToken) {
                highlighted = parent.deadlineToken
                webView.callAsyncJavaScript("markDeadline(token)", arguments: ["token": highlighted ?? ""],
                                           in: nil, in: .page, completionHandler: nil)
            }
        }

        func focus() {
            focusRequested = true
            focusIfReady()
        }

        @objc private func windowReady(_ notification: Notification) {
            focusIfReady()
        }

        func focusIfReady() {
            // A preloaded page can finish loading while its frame is still zero.
            guard focusRequested, loaded, let webView = webView as? PhoneEditorWebView,
                  webView.hasViewport, !webView.bounds.isEmpty else { return }
            guard parent.compact else {
                focusRequested = false
                webView.requestInput(focusDocument: true)
                return
            }
            guard webView.readyForInput, focusRecovery == nil else { return }
            // Leave the layout pass before requesting the keyboard. A successful
            // native request alone doesn't mean the editable DOM took focus.
            focusRecovery = Task { @MainActor [weak self, weak webView] in
                defer { if !Task.isCancelled { self?.focusRecovery = nil } }
                for delay in [0, 100, 240] {
                    if delay > 0 {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    }
                    guard !Task.isCancelled, let self, let webView, self.focusRequested,
                          self.loaded, self.webView === webView, webView.readyForInput else { return }
                    if self.session.focused && webView.hasInputFocus { break }
                    webView.requestInput(focusDocument: !self.session.focused)
                }
                self?.focusRequested = false
            }
        }

        func cancelPendingFocus() {
            focusRequested = false
            focusRecovery?.cancel()
            focusRecovery = nil
        }

        func dismissKeyboard() {
            cancelPendingFocus()
            webView?.endEditing(true)
            if loaded { webView?.evaluateJavaScript("document.activeElement.blur()") }
        }

        func apply(_ format: String) {
            guard loaded, let webView else { queuedFormat = format; return }
            update()
            _ = webView.becomeFirstResponder()
            webView.callAsyncJavaScript("applyMemoFormat(format); measurePhone()",
                arguments: ["format": format], in: nil, in: .page, completionHandler: nil)
        }

        func insertPlainText(_ value: String) {
            guard loaded, let webView, !value.isEmpty else { return }
            focus()
            webView.callAsyncJavaScript("""
                focusPhone();
                document.execCommand('insertText', false, value);
                measurePhone();
                """, arguments: ["value": value], in: nil, in: .page, completionHandler: nil)
        }

        private func publish(_ source: String) {
            guard displayed != source else { return }
            displayed = source
            if parent.text != source { parent.text = source }
        }

        func flush(_ completion: @escaping (Bool) -> Void) {
            // Before first load there is nothing newer than the Swift draft.
            guard loaded, let webView else { completion(true); return }
            webView.callAsyncJavaScript("return finishEditing()", arguments: [:], in: nil, in: .page) { [weak self] result in
                guard let self, self.webView != nil, case let .success(source as String) = result else {
                    completion(false)
                    return
                }
                publish(source)
                completion(true)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard loaded, message.webView === webView, message.frameInfo.isMainFrame else { return }
            if let source = message.body as? String { publish(source); return }
            guard let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
            switch action {
            case "tableSelection":
                let actions = MarkdownTableAction.available(body)
                if session.tableActions != actions { session.tableActions = actions }
            case "tableMenu":
                session.tableMenu = MarkdownTableAction.available(body)
            case "deadline":
                if let token = body["token"] as? String, token == parent.deadlineToken { parent.onDeadlineTap?() }
            case "focus":
                let active = body["focused"] as? Bool == true
                if parent.compact && (!active || (webView as? PhoneEditorWebView)?.hasInputFocus == true) {
                    cancelPendingFocus()
                }
                if active && !session.focused { parent.onBeginEditing() }
                if session.focused != active { session.focused = active }
                if !active { caret = nil }
            case "layout":
                let raw = body["source"] as? Bool == true
                if session.isSource != raw { session.isSource = raw }
                if (!parent.scrolls || parent.compact), let height = body["height"] as? Double, height.isFinite {
                    let next = max(44, ceil(height))
                    if session.height != next { session.height = next }
                }
            case "caret":
                guard !parent.scrolls, session.focused, let y = body["y"] as? Double, y.isFinite else { return }
                caret = y
                DispatchQueue.main.async { [weak self] in self?.revealCaret() }
            case "openLink":
                guard let address = body["url"] as? String else { return }
                let prefix = "suishou-journal://day/"
                if address.hasPrefix(prefix) {
                    parent.onJournalLink?(String(address.dropFirst(prefix.count)))
                    return
                }
                guard let url = URL(string: address),
                      let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                      url.host?.isEmpty == false, url.user == nil, url.password == nil else { return }
                UIApplication.shared.open(url)
            case "close": dismissKeyboard()
            default: break
            }
        }

        private func revealCaret() {
            guard let webView, let caret else { return }
            var view = webView.superview
            while let current = view {
                if let scroll = current as? UIScrollView {
                    let rect = CGRect(x: 0, y: max(0, caret - 36), width: 1, height: 64)
                    scroll.scrollRectToVisible(webView.convert(rect, to: scroll), animated: false)
                    return
                }
                view = current.superview
            }
        }
    }

    private static let phoneScript = #"""
    window.phoneMarkdown = true;
    // The shared page's default hint belongs to an empty desktop editor.
    // configurePhone installs the actual hint with the initial content.
    noteInput.removeAttribute("data-placeholder");
    const phoneStyle = document.createElement("style");
    phoneStyle.textContent = `
      html, body { background:transparent; -webkit-text-size-adjust:100%; }
      :root { --ink:#1c1d21; --muted:#70716d; --accent:#395ddd; line-height:1.55; }
      @media (prefers-color-scheme:dark) {
        :root { --ink:#f8f7f3; --muted:#aaa9a6; --accent:#93adff; }
      }
      #note { padding:3px 0 9px; caret-color:var(--accent); line-break:strict; overflow-wrap:break-word; }
      html.quick-entry { overflow-x:clip; }
      .quick-entry #note { position:relative; width:100%; text-align:start; }
      .quick-entry #note:is(:empty, [data-blank-line])::before {
        content:attr(data-placeholder); position:absolute; inset:3px 0 auto;
        pointer-events:none; color:var(--muted); opacity:.72;
      }
      #note[data-memo] { padding:0 0 32px; }
      #note[data-memo]:not([data-prose]) > :is(p, div:not(.md-table), h1):first-child {
        font:600 var(--title-size, 1.29rem)/1.22 -apple-system, BlinkMacSystemFont, sans-serif;
        padding:8px 0;
        margin:0 0 11px;
      }
      #note[data-memo] > p:first-child:has(> br:only-child):not(:has(+ *))::before { content:attr(data-placeholder); }
      body.inline { min-height:100%; height:auto; cursor:text; }
      body.inline #note { height:auto; min-height:max(44px, 100vh); }
      body.inline #raw { min-height:140px; overflow:hidden; }
      #raw { font-size:max(16px,.94rem); padding:4px 0; background:transparent; vertical-align:top; }
      #preview { display:none; }
      \#(RecordTimeColor.highlightCSS)
      #note::highlight(deadline) { color:var(--record-date); background-color:color-mix(in srgb, var(--record-date) 16%, transparent); }
      .md-table { font-size:max(14px,.85rem); line-height:1.5; overscroll-behavior-x:contain; }
      th,td { padding:.6em .5em; min-width:5.3em; }
      .markdown-check input { width:1.1rem; height:1.1rem; vertical-align:-.16rem; }
      ul, ol { padding-inline-start:1.25em; }
      blockquote { padding-right:0; }
    `;
    document.head.append(phoneStyle);

    // Track only transitions into/out of a table or changes to available
    // commands. Ordinary typing should not rebuild the SwiftUI toolbar.
    let tableShape = "";
    function reportTable() {
      const cell = rawInput.hidden && selectedTableCell();
      const lines = cell ? cell.closest("table").rows : null;
      const rows = lines?.length || 0, columns = lines?.[0]?.cells.length || 0;
      const shape = rows ? rows + "/" + columns : "";
      if (tableShape === shape) return;
      tableShape = shape;
      window.webkit.messageHandlers.taskMarkdown.postMessage({action:"tableSelection", rows, columns});
    }
    document.addEventListener("selectionchange", reportTable);
    let tableHold, holdPoint;
    function cancelTableHold() { clearTimeout(tableHold); holdPoint = null; }
    noteInput.addEventListener("touchstart", event => {
      cancelTableHold();
      const cell = event.target.closest("th,td");
      if (!cell || event.touches.length !== 1) return;
      const touch = event.touches[0];
      holdPoint = {x:touch.clientX, y:touch.clientY};
      tableHold = setTimeout(() => { cancelTableHold(); requestTableMenu(cell); }, 420);
    }, {passive:true});
    noteInput.addEventListener("touchmove", event => {
      if (!holdPoint) return;
      const touch = event.touches[0];
      if (!touch || Math.hypot(touch.clientX-holdPoint.x, touch.clientY-holdPoint.y) > 10) cancelTableHold();
    }, {passive:true});
    for (const event of ["touchend","touchcancel","scroll"]) {
      noteInput.addEventListener(event, cancelTableHold, {capture:true, passive:true});
    }

    // Paint a range without modifying the editable DOM, IME selection or Markdown.
    let deadlineToken = "", deadlineRange = null, composingDate = false;
    function markDeadline(token) {
      deadlineToken = token;
      deadlineRange = null;
      CSS.highlights?.delete("deadline");
      if (!token || composingDate || !rawInput.hidden) return;
      const walker = document.createTreeWalker(noteInput, NodeFilter.SHOW_TEXT);
      let content = "", nodes = [];
      while (walker.nextNode()) {
        const node = walker.currentNode;
        if (node.parentElement.closest("code,pre,a")) continue;
        nodes.push([node, content.length]);
        content += node.data.replace(/\u00a0/g, " ");
      }
      const start = content.indexOf(token.replace(/\u00a0/g, " "));
      if (start < 0) return;
      const end = start + token.length;
      const range = document.createRange();
      for (const [node, offset] of nodes) {
        if (start >= offset && start < offset + node.length) range.setStart(node, start - offset);
        if (end > offset && end <= offset + node.length) {
          range.setEnd(node, end - offset);
          break;
        }
      }
      deadlineRange = range;
      if (CSS.highlights && window.Highlight) CSS.highlights.set("deadline", new Highlight(range));
    }
    noteInput.addEventListener("compositionstart", () => { composingDate = true; markDeadline(deadlineToken); });
    noteInput.addEventListener("compositionend", () => { composingDate = false; markDeadline(deadlineToken); });
    noteInput.addEventListener("input", () => { markDeadline(deadlineToken); measurePhone(); });

    // Consume at most one chunk per real repeating key. Never synthesize
    // deletion from a timer: a tap, an IME edit or a lost key-up must be safe.
    let heldBackspace = null;
    function endBackspace() { heldBackspace = null; }
    for (const type of ["keyup", "blur", "compositionstart", "touchstart", "paste"]) {
      noteInput.addEventListener(type, endBackspace);
    }
    document.addEventListener("visibilitychange", endBackspace);
    function canRepeatBackspace(event) {
      if (!event.repeat || event.key !== "Backspace" || event.defaultPrevented ||
          event.metaKey || event.altKey || event.ctrlKey || event.shiftKey ||
          event.isComposing || composing.active || document.activeElement !== noteInput) return false;
      const selection = currentNoteSelection();
      if (!selection?.isCollapsed) return false;
      const block = elementAt(selection.anchorNode);
      return block === noteInput || (block.parentElement === noteInput && block.matches("p,div:not(.md-table)"));
    }
    function nextBackspace(previous, time) {
      const continuing = previous && time >= previous.time && time - previous.time < 350;
      return {time, count: continuing ? previous.count + 1 : 1, handled: false};
    }
    noteInput.addEventListener("keydown", event => {
      heldBackspace = event.isTrusted && canRepeatBackspace(event)
        ? nextBackspace(heldBackspace, event.timeStamp) : null;
    });

    function deleteStep(press, type, time) {
      if (!press || time < press.time) return "native";
      // Some keyboards keep sending character deletions for the entire
      // hold. Allow the first 20 repeats to delete individual characters.
      const word = type === "deleteWordBackward";
      if (!word && type !== "deleteContentBackward") return "native";
      if (press.handled) {
        // Suppress only the twin word event. Never swallow later native
        // repeats on keyboards that do not pair every input with a keydown.
        return word && press.handled === type && time - press.at < 30 ? "twin" : "native";
      }
      if (time - press.time > 100 || (!word && press.count <= 20)) return "native";
      return "chunk";
    }

    let graphemes;
    function sentenceStart(text, end) {
      // Walk only the current text run, never through another paragraph,
      // a line break, or an inline Markdown boundary.
      graphemes ??= new Intl.Segmenter("zh", {granularity:"grapheme"});
      const parts = graphemes.segment(text);
      const closing = /[”’」』）》】"']/u;
      let start = end, hasText = false;
      for (let count = 0; count < 24 && start > 0; count++) {
        const {segment, index} = parts.containing(start - 1);
        if (index + segment.length !== start || /[\r\n\u2028\u2029]/u.test(segment)) break;
        const punctuation = /[。！？!?；;…]/u.test(segment) ||
          (segment === "." && !(/\d/.test(text[index - 1]) && /\d/.test(text[index + 1])));
        if (hasText && punctuation) {
          // Keep a quoted sentence's closing marks with that sentence.
          while (start < end && closing.test(text[start])) start++;
          break;
        }
        if (!punctuation && !closing.test(segment) && segment.trim()) hasText = true;
        start = index;
      }
      // Avoid stopping halfway through an English word at the size limit.
      if (start && /[a-z]/i.test(text[start - 1]) && /[a-z]/i.test(text[start])) {
        const next = text.slice(start, end).search(/\s/);
        if (next > 0) start += next;
      }
      return start;
    }
    noteInput.addEventListener("beforeinput", event => {
      if (!heldBackspace || !event.isTrusted ||
          !event.cancelable || event.defaultPrevented || event.isComposing || composing.active) return;
      const step = deleteStep(heldBackspace, event.inputType, event.timeStamp);
      if (step === "native") return;
      if (step === "twin") { event.preventDefault(); return; }
      const press = heldBackspace;
      heldBackspace = null; // Fall back to native editing for an unsupported range.
      const selection = currentNoteSelection();
      if (!selection?.isCollapsed || document.activeElement !== noteInput || !Intl.Segmenter) return;
      const node = selection.anchorNode, end = selection.anchorOffset;
      const block = elementAt(node);
      const target = event.getTargetRanges()[0];
      if (!target) return;
      const join = !end && block !== noteInput && !block.contains(target.startContainer) &&
        block.contains(target.endContainer);
      if (!join && (node.nodeType !== Node.TEXT_NODE || !end || target.endContainer !== node ||
          target.endOffset !== end || target.startContainer !== node)) return;
      const start = join ? end : sentenceStart(node.data, end);
      if (!join && start === end) return;
      press.handled = event.inputType;
      press.at = event.timeStamp;
      heldBackspace = press;
      event.preventDefault();
      // At a paragraph boundary one ordinary Backspace joins the lines.
      if (!join) selection.setBaseAndExtent(node, start, node, end);
      // An editing command preserves WebKit's undo stack and the input bridge.
      if (!document.execCommand("delete") && node.isConnected) {
        selection.collapse(node, end);
      }
    });
    noteInput.addEventListener("click", event => {
      if (!deadlineRange || composingDate || !getSelection()?.isCollapsed) return;
      for (const rect of deadlineRange.getClientRects()) {
        if (event.clientX >= rect.left && event.clientX <= rect.right &&
            event.clientY >= rect.top && event.clientY <= rect.bottom) {
          window.webkit.messageHandlers.taskMarkdown.postMessage({action:"deadline",token:deadlineToken});
          break;
        }
      }
    });
    function configurePhone(scrolls, hint, size, compact, titleSize) {
      lastLayout = undefined;
      document.documentElement.classList.toggle("quick-entry", compact);
      document.body.classList.toggle("inline", !scrolls);
      document.documentElement.style.fontSize = size + "px";
      document.documentElement.style.setProperty("--title-size", titleSize + "px");
      noteInput.dataset.placeholder = hint;
      rawInput.placeholder = hint;
    }
    // Keep the whole gesture inside WebKit, so the editable element can
    // receive the keyboard directly from the title's native text field.
    document.addEventListener("click", event => {
      if (!document.body.classList.contains("inline")) return;
      if (event.target === document.body || event.target === document.documentElement ||
          (event.target === noteInput && event.clientY > lastLayout?.height)) focusPhone(true);
    });
    // UITextView and the DOM both count UTF-16. Paragraph separators
    // and Markdown delimiters can disappear when Markdown is rendered.
    function resumeQuickEntry(value, start, end, format) {
      focusPhone(true);
      if (!rawInput.hidden) return;
      const rendered = noteInput.textContent;
      function point(n) {
        const prefix = value.slice(0, n).replace(/\r\n?/g, "\n");
        const suffix = value.slice(n).replace(/\r\n?/g, "\n");
        if (rendered.startsWith(prefix)) return noteTextPoint(prefix.length, prefix.endsWith("\n"));
        if (rendered.endsWith(suffix)) return noteTextPoint(rendered.length - suffix.length, true);
        return noteTextPoint(prefix.replace(/\n{2,}/g, "").length, prefix.endsWith("\n"));
      }
      if (start < value.length) {
        getSelection().setBaseAndExtent(...point(start), ...point(end));
      } else {
        let node = noteInput.lastElementChild;
        while (node?.matches("ul,ol,blockquote") && node.lastElementChild) node = node.lastElementChild;
        if (node?.matches("p,li,pre,h1,h2,h3,h4,h5,h6,blockquote")) {
          if (!node.childNodes.length) node.append(document.createElement("br"));
          const range = document.createRange();
          range.selectNodeContents(node);
          range.collapse(!node.textContent);
          getSelection().removeAllRanges();
          getSelection().addRange(range);
        }
      }
      if (format) applyMemoFormat(format);
    }
    function focusPhone(atEnd = false) {
      if (atEnd && !composing.active) {
        if (!rawInput.hidden) {
          rawInput.focus();
          rawInput.setSelectionRange(rawInput.value.length, rawInput.value.length);
        } else {
          restoreCursor({});
        }
        reportCaret();
        return;
      }
      if (!rawInput.hidden) rawInput.focus();
      else if (document.documentElement.classList.contains("quick-entry") && noteInput.matches(":empty")) {
        restoreCursor({scroll:0});
      }
      else if (!currentNoteSelection()) restoreCursor({});
      else noteInput.focus({preventScroll:true});
    }
    let lastLayout;
    // A dictated paragraph is often the entire note. Reserve title styling
    // for short first lines and explicit headings, without rewriting Markdown.
    function measureMemoHeading() {
      if (!noteInput.hasAttribute("data-memo") || !rawInput.hidden) return;
      const first = noteInput.firstElementChild;
      const paragraph = first?.matches("p, div:not(.md-table)");
      // Don't resize a paragraph under the user's caret as they type.
      if (paragraph && document.activeElement === noteInput && first.contains(currentNoteSelection()?.focusNode)) return;
      // About two lines at the regular title size (28 Chinese characters).
      const text = paragraph ? first.textContent.trim() : "";
      noteInput.toggleAttribute("data-prose", text.length > 56 || text.replace(/[^\x00-\x7f]/g, "xx").length > 56);
    }
    noteInput.addEventListener("blur", measureMemoHeading);
    function measurePhone() {
      if (!innerWidth) return;
      measureMemoHeading();
      reportTable();
      const raw = !rawInput.hidden;
      // WebKit may leave a solitary BR after deleting the last character.
      noteInput.toggleAttribute("data-blank-line", noteInput.childNodes.length === 1 &&
          noteInput.firstChild.nodeName === "BR");
      if (!raw && noteInput.firstElementChild?.matches("p:has(>br:only-child)")) {
        noteInput.firstElementChild.dataset.placeholder = noteInput.dataset.placeholder;
      }
      if (raw && document.body.classList.contains("inline")) {
        rawInput.style.height = "auto";
        rawInput.style.height = rawInput.scrollHeight + "px";
      }
      let height = (raw ? rawInput : noteInput).getBoundingClientRect().height;
      if (!raw) {
        const content = document.createRange();
        content.selectNodeContents(noteInput);
        height = Math.max(44, content.getBoundingClientRect().bottom - noteInput.getBoundingClientRect().top + 12);
      }
      if (deadlineToken && !raw && !deadlineRange) markDeadline(deadlineToken);
      if (lastLayout?.source === raw && lastLayout?.height === height) return;
      lastLayout = {action:"layout", source:raw, height};
      window.webkit.messageHandlers.taskMarkdown.postMessage(lastLayout);
    }
    const phoneLayoutObserver = new ResizeObserver(measurePhone);
    phoneLayoutObserver.observe(noteInput);
    phoneLayoutObserver.observe(rawInput);
    function reportCaret() {
      if (!document.body.classList.contains("inline")) return;
      if (document.activeElement === rawInput && rawInput.selectionStart === rawInput.value.length) {
        window.webkit.messageHandlers.taskMarkdown.postMessage({action:"caret", y:rawInput.getBoundingClientRect().bottom});
        return;
      }
      if (document.activeElement !== noteInput) return;
      const selection = currentNoteSelection();
      if (!selection?.isCollapsed) return;
      const range = selection.getRangeAt(0);
      const rect = range.getBoundingClientRect();
      const y = rect.height ? rect.bottom :
        selection.anchorNode === noteInput && selection.anchorOffset > 0 ? lastLayout?.height :
        elementAt(selection.anchorNode)?.getBoundingClientRect().top;
      if (Number.isFinite(y)) window.webkit.messageHandlers.taskMarkdown.postMessage({action:"caret", y});
    }
    document.addEventListener("selectionchange", reportCaret);
    window.addEventListener("resize", reportCaret);
    rawInput.addEventListener("input", measurePhone);
    noteInput.addEventListener("beforeinput", event => {
      if (event.inputType !== "insertParagraph" || event.defaultPrevented || !event.cancelable ||
          event.isComposing || composing.active || editingCheck || !rawInput.hidden) return;
      if (tableKey({key:"Enter"}, currentNoteSelection())) {
        event.preventDefault();
        publishMarkdown();
      }
    });
    """#
}
