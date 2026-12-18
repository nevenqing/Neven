import AppKit
import SwiftUI

@MainActor
enum RecordMenuTracking {
    static private(set) weak var window: NSWindow?

    static func popUp(_ menu: NSMenu, event: NSEvent, in view: NSView) {
        window = view.window
        defer { window = nil }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

enum RecordMenuAction {
    enum Icon {
        case symbol(String)
        case image(NSImage)
    }

    case command(String, icon: Icon?, checked: Bool, action: () -> Void)
    case submenu(String, icon: NevenActionIcon, children: [RecordMenuAction])

    init(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
        self = .command(title, icon: symbol.map(Icon.symbol), checked: false, action: action)
    }

    init(_ title: String, image: NSImage, checked: Bool = false, action: @escaping () -> Void) {
        self = .command(title, icon: .image(image), checked: checked, action: action)
    }

    init(_ title: String, icon: NevenActionIcon = .folder, children: [RecordMenuAction]) {
        self = .submenu(title, icon: icon, children: children)
    }
}

extension View {
    func recordContextMenu(
        id: UUID,
        _ actions: @autoclosure @escaping () -> [RecordMenuAction] = [],
        deleteTitle: String = "删除",
        onOpen: ((UUID) -> Void)? = nil,
        onDelete: @escaping (UUID) -> Void
    ) -> some View {
        overlay {
            GeometryReader { proxy in
                RecordContextMenu(snapshot: RecordContextMenu.Snapshot(
                    id: id, frame: proxy.frame(in: .global), visible: Self.recordVisibleBounds(proxy),
                    actions: actions, deleteTitle: deleteTitle, onOpen: onOpen, onDelete: onDelete
                ))
                .id(id)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityAction(named: Text(deleteTitle)) { onDelete(id) }
    }

    private static func recordVisibleBounds(_ proxy: GeometryProxy) -> CGRect {
        let localBounds = CGRect(origin: .zero, size: proxy.size)
        let scrollBounds = [proxy.bounds(of: .scrollView), proxy.bounds(of: .scrollView(axis: .horizontal)),
                            proxy.bounds(of: .scrollView(axis: .vertical))]
        return scrollBounds.compactMap { $0 }.reduce(localBounds) { $0.intersection($1) }
    }
}

private struct RecordContextMenu: NSViewRepresentable {
    struct Snapshot {
        let id: UUID
        let frame: CGRect
        let visible: CGRect
        let actions: () -> [RecordMenuAction]
        let deleteTitle: String
        let onOpen: ((UUID) -> Void)?
        let onDelete: (UUID) -> Void
    }

    let snapshot: Snapshot

    func makeNSView(context: Context) -> MenuSurface { MenuSurface() }

    func updateNSView(_ view: MenuSurface, context: Context) {
        view.snapshot = context.environment.isEnabled ? snapshot : nil
    }

    static func dismantleNSView(_ view: MenuSurface, coordinator: ()) {
        view.retire()
    }

    final class MenuSurface: NSView {
        private static let surfaces = NSHashTable<MenuSurface>.weakObjects()
        private static var clickMonitor: Any?
        private static let layoutTolerance: CGFloat = 1

        var snapshot: Snapshot?

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                Self.surfaces.add(self)
                if Self.clickMonitor == nil {
                    Self.clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
                        let handled = MainActor.assumeIsolated { Self.handleClick(event) }
                        return handled ? nil : event
                    }
                }
            } else {
                unregister()
            }
        }

        func retire() {
            snapshot = nil
            unregister()
        }

        private func unregister() {
            Self.surfaces.remove(self)
            if Self.surfaces.allObjects.isEmpty, let monitor = Self.clickMonitor {
                NSEvent.removeMonitor(monitor)
                Self.clickMonitor = nil
            }
        }

        private struct PositionedRow {
            let surface: MenuSurface
            let snapshot: Snapshot
            let location: CGPoint
            let visible: CGRect

            var swiftUIPoint: CGPoint {
                CGPoint(x: snapshot.frame.minX + location.x, y: snapshot.frame.minY + location.y)
            }
        }

        private static func handleClick(_ event: NSEvent) -> Bool {
            guard event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
                  let window = event.window else { return false }
            var rows: [PositionedRow] = []
            for surface in surfaces.allObjects where surface.window === window && !surface.isHiddenOrHasHiddenAncestor {
                guard surface.snapshot != nil else { continue }
                let nativePoint = surface.convert(event.locationInWindow, from: nil)
                let nativeBounds = surface.bounds.intersection(surface.visibleRect)
                if let row = surface.positionedRow(at: nativePoint, visibleBounds: nativeBounds) {
                    rows.append(row)
                } else if surface.snapshot?.visible.isEmpty != true, nativeBounds.contains(nativePoint) {
                    // An incomplete or unaligned overlay under this click makes the target ambiguous.
                    return false
                }
            }
            let matches = rows.filter { $0.visible.contains($0.location) }
            guard matches.count == 1, let selected = matches.first else { return false }

            // Independent SwiftUI frames must agree with the AppKit overlay locations in this window.
            // This also prevents a reused or misplaced overlay from claiming a neighbouring row.
            let point = selected.swiftUIPoint
            guard rows.allSatisfy({ row in
                abs(row.swiftUIPoint.x - point.x) <= layoutTolerance
                    && abs(row.swiftUIPoint.y - point.y) <= layoutTolerance
            }), rows.filter({ row in
                row.visible.offsetBy(dx: row.snapshot.frame.minX, dy: row.snapshot.frame.minY).contains(point)
            }).count == 1 else { return false }

            let snapshot = selected.snapshot
            let menu = selected.surface.recordMenu(snapshot)
            snapshot.onOpen?(snapshot.id)
            RecordMenuTracking.popUp(menu, event: event, in: selected.surface)
            return true
        }

        private func positionedRow(at nativePoint: NSPoint, visibleBounds: CGRect) -> PositionedRow? {
            guard let snapshot, !snapshot.frame.isNull, !snapshot.frame.isInfinite,
                  abs(bounds.width - snapshot.frame.width) <= Self.layoutTolerance,
                  abs(bounds.height - snapshot.frame.height) <= Self.layoutTolerance else { return nil }
            let visible = visibleBounds.offsetBy(dx: -bounds.minX, dy: -bounds.minY).intersection(snapshot.visible)
            guard !visible.isEmpty else { return nil }
            let location = CGPoint(x: nativePoint.x - bounds.minX, y: nativePoint.y - bounds.minY)
            return PositionedRow(surface: self, snapshot: snapshot, location: location, visible: visible)
        }

        private func recordMenu(_ snapshot: Snapshot) -> NSMenu {
            let actions = snapshot.actions()
            let menu = makeMenu(actions)
            if !actions.isEmpty {
                menu.addItem(.separator())
            }
            let deleteTitle = snapshot.deleteTitle
            let delete = makeItem(deleteTitle) { snapshot.onDelete(snapshot.id) }
            delete.attributedTitle = NSAttributedString(string: deleteTitle, attributes: [.foregroundColor: NSColor.systemRed])
            delete.image = NevenActionIcon.trash.template(16)
            menu.addItem(delete)
            return menu
        }

        private func makeMenu(_ actions: [RecordMenuAction]) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for action in actions {
                switch action {
                case let .command(title, icon, checked, run):
                    let item = makeItem(title, action: run)
                    switch icon {
                    case .symbol(let name):
                        item.image = NevenActionIcon.resolve(name)?.template(16) ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
                    case .image(let source):
                        let sized = source.copy() as? NSImage
                        sized?.size = NSSize(width: 16, height: 16)
                        item.image = sized
                    case nil:
                        break
                    }
                    item.state = checked ? .on : .off
                    menu.addItem(item)
                case let .submenu(title, icon, children):
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.image = icon.template(16)
                    item.submenu = makeMenu(children)
                    menu.addItem(item)
                }
            }
            return menu
        }

        private func makeItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(selectItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuCallback(action: action)
            return item
        }

        @objc private func selectItem(_ item: NSMenuItem) {
            guard let callback = item.representedObject as? MenuCallback else { return }
            callback.dispatch()
        }

    }
}

@MainActor
private final class MenuCallback {
    private var action: (() -> Void)?

    init(action: @escaping () -> Void) { self.action = action }

    func dispatch() {
        guard let action else { return }
        self.action = nil
        DispatchQueue.main.async { action() }
    }
}

