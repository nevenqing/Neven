import SwiftUI
import UIKit

/// Keep plain paste and keyboard input on the same UIKit text input client.
/// Open the Markdown surface only once, when the content or toolbar needs it.
struct PhoneQuickEntryEditor: View {
    @Binding var text: String
    let session: PhoneMarkdownSession
    let placeholder: String
    let deadlineToken: String?
    let onDeadlineTap: () -> Void
    @State private var transfer: PhoneEntryTransfer?
    @State private var composing = false

    var body: some View {
        if let transfer {
            PhoneMarkdownEditor(text: $text, session: session, isMemo: false, autoFocus: true,
                                placeholder: placeholder, compact: true, deadlineToken: deadlineToken,
                                onDeadlineTap: onDeadlineTap, entryTransfer: transfer)
        } else {
            PlainEntry(text: $text, session: session, composing: $composing,
                       deadlineToken: deadlineToken, onDeadlineTap: onDeadlineTap) { transfer = $0 }
                // UIKit may cover a label inside UITextView with its text canvas.
                // Mirror the first line's inset without intercepting taps or the caret.
                .overlay(alignment: .topLeading) {
                    if text.isEmpty && !composing {
                        Text(placeholder)
                            .font(.body)
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .padding(.top, PlainEntry.topInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: text, initial: true) { _, value in
                    guard let editor = session.coordinator as? PlainEntry.Coordinator,
                          !value.isEmpty, Self.markup.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                    else { return }
                    editor.showMarkdown()
                }
        }
    }

    private static let markup = try! NSRegularExpression(pattern:
        #"(?m)^ {0,3}(?:#{1,6}[ \t]|>|[-+*][ \t]|\d{1,9}[.)][ \t]|\x60{3}|~{3}|([*_-])(?:[ \t]*\1){2,}[ \t]*$|\|?[ \t]*:?-+:?[ \t]*\|[ \t]*:?-+)|\*\*[^*\n]+\*\*|(?<!\*)\*[^*\n]+\*|__[^_\n]+__|~~[^~\n]+~~|\x60[^\x60\n]+\x60|\[[^\]\n]*\]\([^\n)]+\)"#)
}

private struct PlainEntry: UIViewRepresentable {
    static let topInset: CGFloat = 4
    @Binding var text: String
    let session: PhoneMarkdownSession
    @Binding var composing: Bool
    let deadlineToken: String?
    let onDeadlineTap: () -> Void
    let handoff: (PhoneEntryTransfer) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EntryTextView {
        let view = EntryTextView(usingTextLayoutManager: true)
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = UIEdgeInsets(top: Self.topInset, left: 0, bottom: 9, right: 0)
        view.contentInsetAdjustmentBehavior = .never
        view.keyboardDismissMode = .interactive
        view.accessibilityIdentifier = "phoneNewRecordText"
        let coordinator = context.coordinator
        session.coordinator = coordinator
        view.delegate = coordinator
        coordinator.view = view
        view.onLayout = { [weak coordinator] in coordinator?.layout() }
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = coordinator
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: EntryTextView, context: Context) {
        let editor = context.coordinator
        editor.parent = self
        // A restored draft may arrive after the view is mounted. Never write
        // SwiftUI echoes back over the keyboard's marked text or undo history.
        guard view.markedTextRange == nil else { return }
        if editor.displayed != text {
            editor.repeats.reset()
            editor.displayed = text
            view.text = text
            view.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
        editor.highlight(deadlineToken)
    }

    static func dismantleUIView(_ view: EntryTextView, coordinator: Coordinator) {
        view.delegate = nil
        view.onLayout = nil
        coordinator.cancelPendingFocus()
        coordinator.view = nil
        if coordinator.parent.session.coordinator === coordinator {
            coordinator.parent.session.coordinator = nil
        }
    }

    final class EntryTextView: UITextView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, PhoneEditing {
        var parent: PlainEntry
        weak var view: EntryTextView?
        var displayed = ""
        let repeats = NativeRepeat()
        private var pendingFocus = true
        private var scheduled = false
        private var highlighted: NSRange?
        private var session: PhoneMarkdownSession { parent.session }

        init(_ parent: PlainEntry) {
            self.parent = parent
            super.init()
            for name in [UIWindow.didBecomeKeyNotification, UIScene.didActivateNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(layout), name: name, object: nil)
            }
        }

        @objc func layout() {
            guard !scheduled, let view, view.window != nil, !view.bounds.isEmpty else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                guard let view = self.view, session.coordinator === self, let window = view.window else { return }
                let height = max(44, ceil(view.contentSize.height))
                if session.height != height { session.height = height }
                if pendingFocus, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive {
                    pendingFocus = !view.becomeFirstResponder()
                }
            }
        }

        func focus() { pendingFocus = true; layout() }
        func cancelPendingFocus() { pendingFocus = false }
        func dismissKeyboard() { cancelPendingFocus(); view?.resignFirstResponder() }
        func textViewDidBeginEditing(_ textView: UITextView) {
            pendingFocus = false
            session.focused = true
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            repeats.reset()
            guard session.coordinator === self else { return }
            textViewDidChange(textView)
            session.focused = false
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            repeats.shouldChange(textView, range: range, text: text)
        }

        func textViewDidChange(_ textView: UITextView) {
            let marked = textView.markedTextRange != nil
            if parent.composing != marked { parent.composing = marked }
            guard !marked else { repeats.reset(); return }
            guard let value = textView.text, value != displayed else { return }
            displayed = value
            parent.text = value
        }

        func flush(_ completion: @escaping (Bool) -> Void) {
            guard let view else { completion(false); return }
            if view.markedTextRange != nil { view.unmarkText() }
            textViewDidChange(view)
            completion(view.markedTextRange == nil)
        }

        func insertPlainText(_ value: String) {
            guard let view, !value.isEmpty else { return }
            focus()
            view.insertText(value)
            textViewDidChange(view)
        }

        func showMarkdown(format: String? = nil) {
            guard let view, view.markedTextRange == nil, session.coordinator === self else { return }
            parent.handoff(PhoneEntryTransfer(selection: view.selectedRange, format: format))
        }

        func apply(_ format: String) {
            flush { if $0 { self.showMarkdown(format: format) } }
        }

        // Rendering attributes do not change the string, the IME or the undo stack.
        func highlight(_ token: String?) {
            guard let view, let manager = view.textLayoutManager, let content = manager.textContentManager else { return }
            let range = token.flatMap { displayed.range(of: $0) }.map { NSRange($0, in: displayed) }
            guard range != nil || highlighted != nil else { return }
            if highlighted != nil {
                manager.removeRenderingAttribute(.foregroundColor, for: content.documentRange)
                manager.removeRenderingAttribute(.backgroundColor, for: content.documentRange)
            }
            highlighted = range
            guard let range, let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let span = NSTextRange(location: start, end: end) else { return }
            let tint = RecordTimeColor.scheduledNative
            manager.addRenderingAttribute(.foregroundColor, value: tint, for: span)
            manager.addRenderingAttribute(.backgroundColor, value: tint.withAlphaComponent(0.16), for: span)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            repeats.reset()
            guard let view, view.markedTextRange == nil, view.selectedRange.length == 0, let highlighted,
                  let start = view.position(from: view.beginningOfDocument, offset: highlighted.location),
                  let end = view.position(from: start, offset: highlighted.length),
                  let range = view.textRange(from: start, to: end) else { return false }
            return view.selectionRects(for: range).contains { $0.rect.contains(touch.location(in: view)) }
        }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            parent.onDeadlineTap()
        }
    }
}

// During a hold iOS first repeats character deletions, then selects a
// whole unit before asking to delete it. A unit may produce several
// didChange callbacks. Replace it once, at the request, never on a timer.
@MainActor
private final class NativeRepeat {
    private var nextCaret: Int?
    private var nextLength = 0
    private var last: TimeInterval = 0
    private var count = 0
    private var applying = false

    func reset() {
        nextCaret = nil
        count = 0
    }

    func shouldChange(_ view: UITextView, range: NSRange, text: String) -> Bool {
        if applying { return true }
        let selection = view.selectedRange
        let length = view.textStorage.length
        guard text.isEmpty, view.isFirstResponder, view.markedTextRange == nil,
              range.length > 0, NSMaxRange(range) <= length,
              NSMaxRange(range) == NSMaxRange(selection),
              let undo = view.undoManager, !undo.isUndoing, !undo.isRedoing else { reset(); return true }

        let now = ProcessInfo.processInfo.systemUptime
        let continues = NSMaxRange(range) == nextCaret && length == nextLength && now - last < 0.46
        last = now
        if selection.length == 0 {
            count = continues ? count + 1 : 1
            nextCaret = range.location
            nextLength = length - range.length
            return true
        }
        // A tap in the editor, a selection without preceding repeats, a
        // paste, an IME composition or a changed caret must stay native.
        guard continues, count >= 12, selection == range else { reset(); return true }
        let original = view.textStorage.string
        let end = NSMaxRange(range)
        guard let expanded = Self.sentenceRange(in: original, before: end),
              let start = view.position(from: view.beginningOfDocument, offset: expanded.location),
              let finish = view.selectedTextRange?.end,
              let target = view.textRange(from: start, to: finish) else { reset(); return true }
        nextCaret = expanded.location
        nextLength = length - expanded.length
        if expanded == range { return true }
        applying = true
        view.replace(target, withText: "")
        applying = false
        return false
    }

    // Offsets are UTF-16 for UIKit, stepping is by whole Swift Characters.
    static func sentenceRange(in text: String, before caret: Int) -> NSRange? {
        guard caret > 0, caret <= text.utf16.count,
              let end = Range(NSRange(location: caret, length: 0), in: text)?.lowerBound else { return nil }
        let closing = "”’」』）》】\"'"
        var start = end
        // Treat the paragraph break as its own unit.
        if text[text.index(before: end)].isNewline {
            while start > text.startIndex && text[text.index(before: start)].isNewline {
                start = text.index(before: start)
            }
            return NSRange(start..<end, in: text)
        }
        var hasText = false
        for _ in 0..<24 {
            guard start > text.startIndex else { break }
            let i = text.index(before: start)
            let c = text[i]
            guard !c.isNewline, c != "\u{FFFC}" else { break }
            let decimal = c == "." && i > text.startIndex && start < text.endIndex &&
                text[text.index(before: i)].isNumber && text[start].isNumber
            let stop = "。！？!?；;…".contains(c) || (c == "." && !decimal)
            if hasText && stop {
                while start < end && closing.contains(text[start]) { start = text.index(after: start) }
                break
            }
            if !stop && !closing.contains(c) && !c.isWhitespace { hasText = true }
            start = i
        }
        if start > text.startIndex && start < end {
            let previous = text[text.index(before: start)], first = text[start]
            if previous.isASCII && previous.isLetter && first.isASCII && first.isLetter {
                guard let space = text[start..<end].firstIndex(where: { $0.isWhitespace }) else { return nil }
                start = text.index(after: space)
            }
        }
        return start < end ? NSRange(start..<end, in: text) : nil
    }
}
