import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct RecordCategoryPicker: View {
    @Binding var selection: CaptureCategory

    var body: some View {
        Picker("分类", selection: $selection) {
            ForEach(CaptureCategory.filingDestinations) { category in Text(category.label).tag(category) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .tint(Color(nsColor: .secondaryLabelColor))
        .foregroundStyle(.secondary)
        .fixedSize()
        .frame(minHeight: 24)
        .help("更改分类")
        .accessibilityIdentifier("recordCategory")
    }
}

/// Keep the field editor active while arrow keys navigate matches. Marked text belongs to the IME.
struct InboxSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let move: (Int) -> Bool
    let open: () -> Bool
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setAccessibilityIdentifier("recordSearch")
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if coordinator.lastFocus != focusRequest {
            coordinator.lastFocus = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: InboxSearchField
        var lastFocus: Int?
        init(_ parent: InboxSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): return parent.move(1)
            case #selector(NSResponder.moveUp(_:)): return parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)): return parent.open()
            case #selector(NSResponder.cancelOperation(_:)): parent.close(); return true
            default: return false
            }
        }
    }
}

struct InboxDeletionShortcut: NSViewRepresentable {
    let undo: () -> Bool

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.undo = undo }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        var undo: (() -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, event.charactersIgnoringModifiers?.lowercased() == "z",
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                      (window.firstResponder as? NSTextView).map({ !$0.isEditable || $0.undoManager?.canUndo != true }) != false
                else { return event }
                // Web content has its own editor/undo stack.
                var view = window.firstResponder as? NSView
                while let current = view {
                    if current is WebKit.WKWebView { return event }
                    view = current.superview
                }
                return self.undo?() == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Store the content offset for each sidebar page, filter, and calendar mode without redrawing on scroll.
final class InboxScrollMemory: ObservableObject {
    var offsets: [String: CGFloat] = [:]
}

struct InboxScrollAnchor: NSViewRepresentable {
    let memory: InboxScrollMemory
    let section: String

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.configure(memory: memory, section: section)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView {
        private weak var memory: InboxScrollMemory?
        private weak var clip: NSClipView?
        private var section: String?
        private var observation: NSObjectProtocol?

        func configure(memory: InboxScrollMemory, section: String) {
            guard self.section != section || self.memory !== memory || clip == nil else { return }
            stop()
            self.memory = memory
            self.section = section
            DispatchQueue.main.async { [weak self] in self?.install(for: section) }
        }

        private func install(for section: String) {
            guard section == self.section, observation == nil, let scroll = enclosingScrollView,
                  let document = scroll.documentView else { return }
            let clip = scroll.contentView
            self.clip = clip
            let target = memory?.offsets[section] ?? 0
            if target != clip.bounds.origin.y {
                if target > 0 { scroll.layoutSubtreeIfNeeded() }
                let upper = max(0, document.bounds.height - clip.bounds.height)
                let offset = min(target, upper)
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: offset))
                scroll.reflectScrolledClipView(clip)
            }
            clip.postsBoundsChangedNotifications = true
            observation = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                  object: clip, queue: .main) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    guard let self, self.section == section, let clip else { return }
                    self.memory?.offsets[section] = clip.bounds.origin.y
                }
            }
        }

        func stop() {
            if let observation { NotificationCenter.default.removeObserver(observation) }
            observation = nil
            clip = nil
            section = nil
        }
    }
}

struct DeletedRecordThumbnail: View {
    let record: Capture

    var body: some View {
        InboxAttachmentThumbnail(record: record, size: 38, usesCategoryIcon: true)
    }
}

struct InboxAttachmentThumbnail: View {
    let record: Capture
    let size: CGFloat
    var usesCategoryIcon = false
    @State private var thumbnail: (attachment: CaptureAttachment, image: NSImage)?

    var body: some View {
        if usesCategoryIcon || (record.attachment?.count ?? 0) > 0 {
            Group {
                if let thumbnail, thumbnail.attachment == record.attachment {
                    Image(nsImage: thumbnail.image).resizable().scaledToFit()
                } else if usesCategoryIcon {
                    record.category.moduleGlyph.glyph(min(20, size * 0.75)).foregroundStyle(record.kind.tint)
                } else {
                    Image(systemName: fallbackSymbol)
                        .foregroundStyle(SuishouTheme.muted)
                }
            }
            .frame(width: size, height: size)
            .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
            .task(id: record.attachment) {
                thumbnail = nil
                guard let attachment = record.attachment else { return }
                let maxPixels = usesCategoryIcon ? 88 : max(1, Int(ceil(size * 2)))
                let image: NSImage?
                switch attachment {
                case .image(let data):
                    image = await ClipboardPreview.imageThumbnail(data, maxPixels: maxPixels)
                case .files(let urls):
                    let images = urls.filter(Self.isImage)
                    let preview = images.isEmpty ? nil : await ClipboardPreview.fileThumbnail(images, maxPixels: maxPixels)
                    if let preview { image = preview.image }
                    else if !usesCategoryIcon, !Task.isCancelled {
                        let files = urls.filter { !Self.isImage($0) }
                        image = files.isEmpty ? nil : await ClipboardPreview.fileThumbnail(files, maxPixels: maxPixels)?.image
                    } else { image = nil }
                }
                if let image, !Task.isCancelled { thumbnail = (attachment, image) }
            }
        }
    }

    private var fallbackSymbol: String {
        switch record.attachment {
        case .image: return "photo"
        case .files(let urls):
            return urls.first.map(Self.isImage) == true ? "photo" : "doc"
        case nil: return "doc"
        }
    }

    private static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }
}

enum InboxSearchMatch {
    static func excerpt(in fields: [String], terms: [String]) -> String? {
        guard !terms.isEmpty else { return nil }
        for field in fields {
            for line in field.split(whereSeparator: \.isNewline).map(String.init) {
                let hits = terms.compactMap { line.localizedStandardRange(of: $0)?.lowerBound }
                guard let first = hits.min() else { continue }
                let start = line.index(first, offsetBy: -18, limitedBy: line.startIndex) ?? line.startIndex
                let end = line.index(first, offsetBy: max(60, terms.map(\.count).max() ?? 0), limitedBy: line.endIndex) ?? line.endIndex
                return (start == line.startIndex ? "" : "…") + line[start..<end] + (end == line.endIndex ? "" : "…")
            }
        }
        return nil
    }

    static func highlight(_ string: String, terms: [String]) -> AttributedString {
        var result = AttributedString(string)
        for term in terms where !term.isEmpty {
            var remainder = string[...]
            while let range = remainder.localizedStandardRange(of: term), !range.isEmpty {
                if let start = AttributedString.Index(range.lowerBound, within: result),
                   let end = AttributedString.Index(range.upperBound, within: result) {
                    result[start..<end].backgroundColor = Color.yellow.opacity(0.38)
                }
                remainder = string[range.upperBound...]
            }
        }
        return result
    }
}
