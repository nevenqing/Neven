import AppKit
import SwiftUI

// The choices sit above the shelf window. Keep them in the same native drag
// session so the pointer can cross the window edge without dropping the card.
@MainActor
final class ClipboardInboxDrop: ObservableObject {
    #if BRACKET_PUBLIC_CN
    static let entryType = NSPasteboard.PasteboardType(PublicEdition.base + ".clipboard-entry")
    #else
    static let entryType = NSPasteboard.PasteboardType("com.neven.suishouinbox.clipboard-entry")
    #endif
    weak var anchor: ClipboardDropButton?
    private var choices: NSPanel?
    @Published private(set) var entryID: UUID?

    func begin(_ id: UUID) {
        end()
        entryID = id
        anchor?.needsDisplay = true
    }

    func reveal(near pointer: NSPoint) {
        guard choices == nil, let anchor, let window = anchor.window, let screen = window.screen else { return }
        let icon = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let cellWidth: CGFloat = 74
        let width = cellWidth * CGFloat(CaptureCategory.filingDestinations.count)
        let height: CGFloat = 38
        let area = screen.visibleFrame
        // Keep the palette centered unless that would leave an edge approach
        // outside all three choices. Its position stays fixed until dismissed.
        let reach = (width - cellWidth) / 2
        let center = min(max(icon.midX, pointer.x - reach), pointer.x + reach)
        let x = min(max(center - width / 2, area.minX), area.maxX - width)
        let frame = NSRect(x: x, y: min(icon.maxY, area.maxY - height), width: width, height: height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.appearance = window.appearance
        panel.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        panel.setAccessibilityLabel("选择存入位置")
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 0
        row.distribution = .fillEqually
        row.wantsLayer = true
        row.layer?.cornerRadius = 10
        row.layer?.cornerCurve = .continuous
        row.layer?.masksToBounds = true
        row.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1).cgColor
        row.layer?.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        row.layer?.borderWidth = 1 / screen.backingScaleFactor
        for category in CaptureCategory.filingDestinations {
            let button = ClipboardDropButton(category: category)
            button.drop = self
            row.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        panel.contentView = row
        panel.setFrame(frame, display: false)
        choices = panel
        window.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
    }

    func moved(to screenPoint: NSPoint) {
        guard let choices, let anchor, let window = anchor.window else { return }
        let base = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        if !base.union(choices.frame).insetBy(dx: -7, dy: -5).contains(screenPoint) {
            hideChoices()
        }
    }

    func commit(_ category: CaptureCategory?) -> Bool {
        guard let entryID, let save = anchor?.save else { return false }
        self.entryID = nil
        save(entryID, category)
        return true
    }

    func commitCollection(_ add: (UUID) -> Bool) -> Bool {
        guard let id = entryID, add(id) else { return false }
        entryID = nil
        return true
    }

    func end() {
        entryID = nil
        hideChoices()
        anchor?.showTarget(false)
        anchor?.needsDisplay = true
    }

    private func hideChoices() {
        guard let choices else { return }
        choices.parent?.removeChildWindow(choices)
        choices.orderOut(nil)
        self.choices = nil
    }
}

// Mounted over a group label only for the duration of an internal card drag.
// At rest SwiftUI keeps all click, rename and context-menu handling.
struct ClipboardGroupDropTarget: NSViewRepresentable {
    let drop: ClipboardInboxDrop
    var reveal: (() -> Void)?
    var add: ((UUID) -> Bool)?

    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.registerForDraggedTypes([ClipboardInboxDrop.entryType])
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.cornerCurve = .continuous
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Target, context: Context) {
        view.drop = drop
        view.reveal = reveal
        view.add = add
    }

    final class Target: NSView {
        weak var drop: ClipboardInboxDrop?
        var reveal: (() -> Void)?
        var add: ((UUID) -> Bool)?

        private func accepts(_ sender: NSDraggingInfo) -> Bool {
            guard let source = sender.draggingSource as? ClipboardCardDragView,
                  let drop, let id = drop.entryID else { return false }
            return source.drop === drop && source.entryID == id
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard accepts(sender) else { return [] }
            let accent = NSColor(srgbRed: 0.48, green: 0.64, blue: 1, alpha: 1)
            layer?.backgroundColor = accent.withAlphaComponent(0.26).cgColor
            layer?.borderColor = accent.cgColor
            layer?.borderWidth = 1
            reveal?()
            return add == nil ? [] : .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepts(sender) && add != nil ? .copy : []
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            accepts(sender) && add != nil
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard accepts(sender), let add,
                  bounds.contains(convert(sender.draggingLocation, from: nil)) else { return false }
            return drop?.commitCollection(add) == true
        }
    }
}

@MainActor
final class ClipboardDropButton: NSButton {
    let category: CaptureCategory?
    weak var drop: ClipboardInboxDrop?
    var save: ((UUID, CaptureCategory?) -> Void)?
    var selectedID: UUID?
    private var isDropTarget = false
    private static let accent = NSColor(srgbRed: 0.48, green: 0.64, blue: 1, alpha: 1)

    init(category: CaptureCategory?) {
        self.category = category
        super.init(frame: .zero)
        title = category?.label ?? "拖入括号清单"
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryPushIn)
        let icon = NSImageView()
        let side: CGFloat
        if let category {
            icon.image = category.moduleGlyph.menuImage()
            icon.contentTintColor = NSColor(white: 0.91, alpha: 1)
            side = 16
        } else {
            icon.image = SuishouBrand.mark
            side = 20
        }
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = NSColor(white: 0.95, alpha: 1)
        label.setAccessibilityElement(false)
        let content = NSStackView(views: [icon, label])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: side),
            icon.heightAnchor.constraint(equalToConstant: side)
        ])
        setAccessibilityLabel(title)
        setAccessibilityIdentifier(category.map { "clipboardInboxDrop-" + $0.rawValue } ?? "clipboardInboxDrop")
        registerForDraggedTypes([ClipboardInboxDrop.entryType])
        if category == nil {
            toolTip = "拖到这里松手，自动归类；向上拖动可指定任务、笔记或收藏"
            target = self
            action = #selector(chooseDestination)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // AppKit should always deliver a drag to the whole button, including
        // the image, label and the space between them.
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        // Our subviews draw the centered label and image. The normal NSButton
        // cell lays out its image at the leading edge of a wide target.
        let dragging = drop?.entryID != nil
        if category != nil {
            guard isDropTarget else { return }
            Self.accent.withAlphaComponent(0.34).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 4), xRadius: 6, yRadius: 6).fill()
            return
        }
        let width = dragging ? bounds.width - 2 : min(128, bounds.width - 2)
        let height = dragging ? bounds.height - 2 : min(28, bounds.height - 2)
        guard width > 0, height > 0 else { return }
        let face = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        let shape = NSBezierPath(roundedRect: face, xRadius: 8, yRadius: 8)
        if dragging {
            Self.accent.withAlphaComponent(isDropTarget ? 0.24 : 0.09).setFill()
            Self.accent.withAlphaComponent(isDropTarget ? 0.9 : 0.42).setStroke()
        } else {
            NSColor(white: 1, alpha: isHighlighted ? 0.13 : 0.05).setFill()
            NSColor(white: 1, alpha: 0.14).setStroke()
        }
        shape.fill()
        shape.lineWidth = 1 / (window?.backingScaleFactor ?? 1)
        shape.stroke()
    }

    @objc private func chooseDestination() {
        guard selectedID != nil else { return }
        let menu = NSMenu()
        let automatic = NSMenuItem(title: "智能归类", action: #selector(saveSelection(_:)), keyEquivalent: "")
        let eyes = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ink = CGColor(gray: 0, alpha: 1)
            AIEyeArt.draw(in: context, rect: rect.insetBy(dx: 0.5, dy: 0.5), ink: ink, blue: ink)
            return true
        }
        eyes.isTemplate = true
        automatic.image = eyes
        automatic.target = self
        menu.addItem(automatic)
        menu.addItem(.separator())
        for category in CaptureCategory.filingDestinations {
            let item = NSMenuItem(title: category.label, action: #selector(saveSelection(_:)), keyEquivalent: "")
            item.target = self
            item.image = category.moduleGlyph.menuImage()
            item.representedObject = category.rawValue
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: max(0, bounds.midX - menu.size.width / 2), y: bounds.maxY), in: self)
    }

    @objc private func saveSelection(_ item: NSMenuItem) {
        if let selectedID { save?(selectedID, (item.representedObject as? String).flatMap(CaptureCategory.init(rawValue:))) }
    }

    func showTarget(_ highlighted: Bool) {
        guard isDropTarget != highlighted else { return }
        isDropTarget = highlighted
        needsDisplay = true
    }

    private func accepts(_ info: NSDraggingInfo) -> Bool {
        guard let source = info.draggingSource as? ClipboardCardDragView, let drop else { return false }
        return source.drop === drop && drop.entryID != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard accepts(sender) else { return [] }
        showTarget(true)
        if category == nil, let window { drop?.reveal(near: window.convertPoint(toScreen: sender.draggingLocation)) }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { accepts(sender) ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { showTarget(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard accepts(sender), bounds.contains(convert(sender.draggingLocation, from: nil)) else { return false }
        return drop?.commit(category) == true
    }
}

struct ClipboardInboxDropAnchor: NSViewRepresentable {
    let drop: ClipboardInboxDrop
    let selectedID: UUID?
    let save: (UUID, CaptureCategory?) -> Void

    func makeNSView(context: Context) -> ClipboardDropButton { ClipboardDropButton(category: nil) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ClipboardDropButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 92, height: 30))
    }
    func updateNSView(_ view: ClipboardDropButton, context: Context) {
        view.selectedID = selectedID
        view.save = save
        view.drop = drop
        view.isEnabled = selectedID != nil
        drop.anchor = view
    }

    static func dismantleNSView(_ view: ClipboardDropButton, coordinator: ()) {
        if view.drop?.anchor === view { view.drop?.end() }
    }
}

struct ClipboardCardDragSurface: NSViewRepresentable {
    let entry: ClipboardEntry
    let drop: ClipboardInboxDrop
    let headerHeight: CGFloat
    let rename: () -> Void
    let use: () -> Void

    func makeNSView(context: Context) -> ClipboardCardDragView { ClipboardCardDragView() }
    func updateNSView(_ view: ClipboardCardDragView, context: Context) {
        view.entryID = entry.id
        view.title = entry.displayAlias ?? entry.title
        view.headerHeight = headerHeight
        view.rename = rename
        view.drop = drop
        view.use = use
    }
}

final class ClipboardCardDragView: NSView, NSDraggingSource {
    weak var drop: ClipboardInboxDrop?
    var entryID: UUID?
    var title = ""
    var use: (() -> Void)?
    var headerHeight: CGFloat = 0
    var rename: (() -> Void)?
    private var pressedAt: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.modifierFlags.contains(.control) ? nil : event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedAt = nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let pressedAt, bounds.contains(point) else { return }
        if convert(pressedAt, from: nil).y >= bounds.maxY - headerHeight {
            if event.clickCount == 2 { rename?() }
        } else {
            use?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let entryID, let pressedAt, let drop,
              hypot(event.locationInWindow.x - pressedAt.x, event.locationInWindow.y - pressedAt.y) >= 4 else { return }
        self.pressedAt = nil
        let item = NSPasteboardItem()
        item.setString(entryID.uuidString, forType: ClipboardInboxDrop.entryType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let label = NSTextField(labelWithString: String(title.prefix(64)))
        label.font = .systemFont(ofSize: 11, weight: .regular)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        let size = NSSize(width: min(124, max(44, label.intrinsicContentSize.width + 16)), height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(white: 0.12, alpha: 0.86).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            label.cell?.drawInterior(withFrame: rect.insetBy(dx: 7, dy: 3), in: label)
            return true
        }
        let point = convert(event.locationInWindow, from: nil)
        let originY = isFlipped ? point.y + 14 : point.y - size.height - 14
        draggingItem.setDraggingFrame(NSRect(x: point.x + 14, y: originY, width: size.width, height: size.height), contents: image)
        drop.begin(entryID)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { drop?.moved(to: screenPoint) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { drop?.end() }
}
