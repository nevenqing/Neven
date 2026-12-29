import SwiftUI
import WebKit

@MainActor
final class TaskMarkdownEditingSession: ObservableObject {
    enum Format: String { case title, heading, body, bold, bullets, checklist, table, source }

    fileprivate weak var coordinator: TaskMarkdownEditor.Coordinator?
    private var pendingFormats: [Format] = []

    func apply(_ format: Format) {
        // A bookmark may need to mount its empty remark field first.
        pendingFormats.append(format)
        applyPendingFormats()
    }

    fileprivate func applyPendingFormats() {
        guard let coordinator, coordinator.readyForFormatting, !pendingFormats.isEmpty else { return }
        let formats = pendingFormats
        pendingFormats.removeAll()
        for format in formats { coordinator.apply(format) }
    }

    func flush(_ completion: @escaping (Bool) -> Void) {
        guard let coordinator else { completion(true); return }
        coordinator.flush(completion)
    }
}

@MainActor
struct TaskMarkdownEditor: NSViewRepresentable {
    @Binding var markdown: String
    var session: TaskMarkdownEditingSession? = nil
    let recordID: UUID
    var automaticallyFocus = true
    var isMemo = false
    var saveChanges: () -> Void
    var closeEditor: () -> Void
    var onAttachments: ([RecordAttachmentPicker.Input]) -> Void = { _ in }
    var onDroppedAttachments: (([RecordAttachmentPicker.Input]) -> Void)?
    var onAttachmentFailure: () -> Void = {}
    var onFocusChanged: (Bool) -> Void = { _ in }
    var onMemoHeight: ((CGFloat?) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(markdown: $markdown, session: session, recordID: recordID, automaticallyFocus: automaticallyFocus, isMemo: isMemo)
    }

    func makeNSView(context: Context) -> WKWebView {
        let prepared = MarkdownStandby.shared.take()
        let view = prepared ?? AttachmentEditorWebView.makeEmpty()
        view.configuration.userContentController.add(context.coordinator, name: Coordinator.channel)
        view.onAttachments = onAttachments
        view.onDroppedAttachments = onDroppedAttachments
        view.registerForDraggedTypes((view.registeredDraggedTypes + [.fileURL, .png, .tiff]).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        })
        context.coordinator.saveChanges = saveChanges
        context.coordinator.closeEditor = closeEditor
        context.coordinator.onAttachments = onAttachments
        context.coordinator.onDroppedAttachments = onDroppedAttachments
        context.coordinator.onAttachmentFailure = onAttachmentFailure
        context.coordinator.onFocusChanged = onFocusChanged
        context.coordinator.onMemoHeight = onMemoHeight
        view.navigationDelegate = context.coordinator
        context.coordinator.webView = view
        view.onWindowAttached = { [weak coordinator = context.coordinator] in coordinator?.focusIfReady() }
        session?.coordinator = context.coordinator
        if prepared != nil {
            context.coordinator.editorDidLoad()
        } else {
            view.loadHTMLString(Self.editorPage, baseURL: nil)
        }
        MarkdownStandby.shared.prepare(after: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.markdown = $markdown
        context.coordinator.saveChanges = saveChanges
        context.coordinator.closeEditor = closeEditor
        context.coordinator.onAttachments = onAttachments
        context.coordinator.onDroppedAttachments = onDroppedAttachments
        context.coordinator.onAttachmentFailure = onAttachmentFailure
        context.coordinator.onFocusChanged = onFocusChanged
        context.coordinator.onMemoHeight = onMemoHeight
        (view as? AttachmentEditorWebView)?.onAttachments = onAttachments
        (view as? AttachmentEditorWebView)?.onDroppedAttachments = onDroppedAttachments
        context.coordinator.showCurrentMarkdown()
        context.coordinator.updateMemoMeasurement()
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.storePosition()
        coordinator.webView = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.channel)
        view.navigationDelegate = nil
        if let editor = view as? AttachmentEditorWebView {
            editor.onWindowAttached = nil
            editor.onAttachments = nil
            editor.onDroppedAttachments = nil
        }
        if coordinator.session?.coordinator === coordinator { coordinator.session?.coordinator = nil }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let channel = "taskMarkdown"
        var markdown: Binding<String>
        weak var session: TaskMarkdownEditingSession?
        weak var webView: WKWebView?
        var onAttachments: ([RecordAttachmentPicker.Input]) -> Void = { _ in }
        var onDroppedAttachments: (([RecordAttachmentPicker.Input]) -> Void)?
        var onAttachmentFailure: () -> Void = {}
        var onFocusChanged: (Bool) -> Void = { _ in }
        var onMemoHeight: ((CGFloat?) -> Void)?
        private var measuringMemo = false
        var saveChanges: () -> Void = {}
        var closeEditor: () -> Void = {}
        private let positionKey: String
        private var position: [String: Any]?
        private let isMemo: Bool
        private var loaded = false
        private var needsInitialFocus: Bool
        private var displayed: String?
        private var renderRevision = 0

        init(markdown: Binding<String>, session: TaskMarkdownEditingSession?, recordID: UUID, automaticallyFocus: Bool, isMemo: Bool) {
            positionKey = "task.editor.position." + recordID.uuidString
            self.markdown = markdown
            self.session = session
            needsInitialFocus = automaticallyFocus
            self.isMemo = isMemo
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            editorDidLoad()
        }

        fileprivate func editorDidLoad() {
            loaded = true
            showCurrentMarkdown(restoreMemoScroll: isMemo)
            updateMemoMeasurement()
            focusIfReady()
        }

        // Measure the rendered note, not the viewport. Only attached memos
        // need this. Keep the same web view, selection and native undo stack
        // when adding/removing files or switching to Markdown source.
        fileprivate func updateMemoMeasurement() {
            let enabled = onMemoHeight != nil
            guard isMemo, loaded, let webView, measuringMemo != enabled else { return }
            measuringMemo = enabled
            webView.callAsyncJavaScript("""
                window.memoObserver?.disconnect();
                noteInput.style.minHeight = enabled ? "0" : "";
                if (!enabled) return;
                let previous;
                window.memoObserver = new ResizeObserver(() => {
                    const height = noteInput.hidden ? 0 : Math.ceil(noteInput.getBoundingClientRect().height);
                    if (height === previous || !innerWidth) return;
                    previous = height;
                    window.webkit.messageHandlers.taskMarkdown.postMessage({action: "memoHeight", height});
                });
                window.memoObserver.observe(noteInput);
                """, arguments: ["enabled": enabled], in: nil, in: .page, completionHandler: nil)
        }

        fileprivate var readyForFormatting: Bool { loaded && webView?.window != nil }

        func apply(_ format: TaskMarkdownEditingSession.Format) {
            guard let webView else { return }
            webView.window?.makeFirstResponder(webView)
            webView.callAsyncJavaScript("applyMemoFormat(format)", arguments: ["format": format.rawValue], in: nil, in: .page,
                                        completionHandler: nil)
        }

        func focusIfReady() {
            defer { session?.applyPendingFormats() }
            guard loaded, needsInitialFocus, let webView, let window = webView.window else { return }
            needsInitialFocus = false
            // A user may start renaming the task while WebKit is still loading.
            if let text = window.firstResponder as? NSTextView, text.isEditable { return }
            let saved = UserDefaults.standard.dictionary(forKey: positionKey) ?? [:]
            window.makeFirstResponder(webView)
            webView.callAsyncJavaScript("restoreCursor(position)", arguments: ["position": saved], in: nil, in: .page,
                                        completionHandler: nil)
        }

        func storePosition() {
            if let position { UserDefaults.standard.set(position, forKey: positionKey) }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let loadsEditor = !loaded && action.targetFrame?.isMainFrame == true &&
                action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
            decisionHandler(loadsEditor ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let webView, message.webView === webView, message.name == Self.channel,
                  message.frameInfo.isMainFrame else { return }
            if let source = message.body as? String {
                publish(source)
                return
            }
            guard let request = message.body as? [String: Any], let action = request["action"] as? String else { return }
            switch action {
            case "memoHeight":
                if measuringMemo, let height = request["height"] as? Double, height.isFinite, height >= 0 {
                    onMemoHeight?(height > 0 ? CGFloat(height) : nil)
                }
            case "position":
                if let path = request["path"] as? [Int], let offset = request["offset"] as? Int,
                   let absolute = request["absolute"] as? Int, let scroll = request["scroll"] as? Double {
                    position = ["path": path, "offset": offset, "absolute": absolute, "scroll": scroll]
                }
            case "scroll":
                if isMemo, let scroll = request["scroll"] as? Double {
                    var saved = position ?? UserDefaults.standard.dictionary(forKey: positionKey) ?? [:]
                    saved["scroll"] = scroll
                    position = saved
                }
            case "save": saveChanges()
            case "close": closeEditor()
            case "tableMenu":
                (webView as? AttachmentEditorWebView)?.showTableMenu(MarkdownTableAction.available(request))
            case "focus":
                if let focused = request["focused"] as? Bool { onFocusChanged(focused) }
            case "paste", "drop":
                let board = action == "drop" ? NSPasteboard(name: .drag) : .general
                let items = RecordAttachmentPicker.inputs(from: board)
                if items.isEmpty { onAttachmentFailure() }
                else if action == "drop", let onDroppedAttachments { onDroppedAttachments(items) }
                else { onAttachments(items) }
            case "openLink":
                guard let address = request["url"] as? String, let url = URL(string: address) else { return }
                if url.scheme == "suishou-journal", url.host == "day", url.pathComponents.count == 2,
                   url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                   JournalInput.validDay(url.lastPathComponent) {
                    NotificationCenter.default.post(name: .openJournalDay, object: url.lastPathComponent)
                    return
                }
                guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                      url.host?.isEmpty == false, url.user == nil, url.password == nil else { return }
                NSWorkspace.shared.open(url)
            default: break
            }
        }

        private func publish(_ source: String) {
            displayed = source
            if markdown.wrappedValue != source { markdown.wrappedValue = source }
        }

        func showCurrentMarkdown(restoreMemoScroll: Bool = false) {
            guard loaded, let webView, displayed != markdown.wrappedValue else { return }
            let source = markdown.wrappedValue
            displayed = source
            renderRevision += 1
            let scroll = restoreMemoScroll ? UserDefaults.standard.dictionary(forKey: positionKey)?["scroll"] as? Double : nil
            webView.callAsyncJavaScript("setMarkdown(source, isMemo, scroll); window.renderedRevision = revision",
                                        arguments: ["source": source, "isMemo": isMemo, "scroll": scroll ?? -1,
                                                    "revision": renderRevision],
                                        in: nil, in: .page, completionHandler: nil)
        }

        func flush(_ completion: @escaping (Bool) -> Void) {
            // Before the first page load only the Swift draft has content.
            guard loaded else { completion(true); return }
            guard let webView else { completion(false); return }
            let before = displayed
            let revision = renderRevision
            // Wait only when an IME is still finalizing text. A blur can take
            // more than one event turn, especially during rapid navigation.
            let script = """
                if (window.renderedRevision !== revision) return null;
                const value = finishEditing();
                if (!composing.active) return value;
                await new Promise(resolve => {
                    const finish = () => {
                        clearTimeout(timer);
                        document.removeEventListener("compositionend", finish);
                        resolve();
                    };
                    const timer = setTimeout(finish, 100);
                    document.addEventListener("compositionend", finish);
                });
                return composing.active || window.renderedRevision !== revision ? null : currentMarkdown();
                """
            webView.callAsyncJavaScript(script, arguments: ["revision": revision], in: nil, in: .page) { [weak self, weak webView] result in
                guard let self, let webView, self.webView === webView,
                      renderRevision == revision, case let .success(value as String) = result,
                      displayed == before || displayed == value else { completion(false); return }
                publish(value)
                completion(true)
            }
        }
    }

    static let editorPage = MarkdownEditorPage.editorPage
}

/// Keep one blank, fully loaded page for the next selection. A page that has ever
/// held a record is never offered again, including its undo stack and JS bridge.
@MainActor
private final class MarkdownStandby: NSObject, WKNavigationDelegate {
    static let shared = MarkdownStandby()
    private var page: AttachmentEditorWebView?
    private var ready = false

    func take() -> AttachmentEditorWebView? {
        guard ready, let page else { return nil }
        self.page = nil
        ready = false
        return page
    }

    func prepare(after editor: WKWebView) {
        guard page == nil else { return }
        Task { @MainActor [weak editor] in
            // A short burst of switches should only schedule work for the final editor.
            try? await Task.sleep(for: .milliseconds(180))
            guard page == nil, let editor, editor.window != nil, editor.navigationDelegate != nil else { return }
            let next = AttachmentEditorWebView.makeEmpty()
            page = next
            next.navigationDelegate = self
            next.loadHTMLString(TaskMarkdownEditor.editorPage, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === page { ready = true }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        discard(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        discard(webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        discard(webView)
    }

    private func discard(_ webView: WKWebView) {
        guard webView === page else { return }
        page = nil
        ready = false
    }
}

/// Intercept file drags before WebKit attempts to navigate or insert a file URL into the note.
@MainActor
private final class AttachmentEditorWebView: WKWebView {
    static func makeEmpty() -> AttachmentEditorWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        return AttachmentEditorWebView(frame: .zero, configuration: configuration)
    }

    func showTableMenu(_ actions: [MarkdownTableAction]) {
        guard let window, !actions.isEmpty else { return }
        let menu = NSMenu()
        for action in actions {
            if action == .deleteTable { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: action.title, action: #selector(editTable(_:)), keyEquivalent: "")
            item.target = self
            item.image = action.icon.template(16)
            item.representedObject = action.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x").image = NevenActionIcon.cut.template(16)
        menu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c").image = NevenActionIcon.copy.template(16)
        menu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v").image = NevenActionIcon.clipboard.template(16)
        addSourceItem(to: menu)
        menu.popUp(positioning: nil, at: convert(window.mouseLocationOutsideOfEventStream, from: nil), in: self)
    }

    @objc private func editTable(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String else { return }
        window?.makeFirstResponder(self)
        callAsyncJavaScript("editMenuTable(action)", arguments: ["action": action], in: nil, in: .page,
                            completionHandler: nil)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        addSourceItem(to: menu)
    }

    private func addSourceItem(to menu: NSMenu) {
        menu.addItem(.separator())
        let item = menu.addItem(withTitle: "切换 Markdown 源码与排版", action: #selector(toggleSource), keyEquivalent: "m")
        item.image = NevenActionIcon.source.template(16)
        item.keyEquivalentModifierMask = [.command, .shift]
        item.target = self
    }

    @objc private func toggleSource() { evaluateJavaScript("toggleSource()") }

    var onWindowAttached: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onWindowAttached?() }
    }

    var onAttachments: (([RecordAttachmentPicker.Input]) -> Void)?
    var onDroppedAttachments: (([RecordAttachmentPicker.Input]) -> Void)?

    private func accepts(_ board: NSPasteboard) -> Bool {
        board.availableType(from: [.fileURL, .png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif")]) != nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v", let responder = window?.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self), accepts(.general) {
            let inputs = RecordAttachmentPicker.inputs(from: .general)
            if !inputs.isEmpty { onAttachments?(inputs); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accepts(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if accepts(sender.draggingPasteboard) {
            let items = RecordAttachmentPicker.inputs(from: sender.draggingPasteboard)
            if !items.isEmpty { (onDroppedAttachments ?? onAttachments)?(items); return true }
        }
        return super.performDragOperation(sender)
    }
}
