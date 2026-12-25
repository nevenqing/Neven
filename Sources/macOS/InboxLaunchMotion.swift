import AppKit

/// Activation alone must never replace the app icon or fade the window.
@MainActor
final class InboxDockController: NSObject {
    private weak var window: NSWindow?
    private let tile = DockModuleView(frame: .zero)
    private var receivedInitialSelection = false

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        let center = NotificationCenter.default
        center.removeObserver(self)
        restore()
        for name in [NSWindow.willMiniaturizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(restore(_:)), name: name, object: window)
        }
        for name in [NSApplication.didResignActiveNotification, NSApplication.didHideNotification] {
            center.addObserver(self, selector: #selector(restore(_:)), name: name, object: NSApp)
        }
    }

    func select(_ module: NevenModule?) {
        guard receivedInitialSelection else { receivedInitialSelection = true; return }
        guard let module, let window, NSApp.isActive, !NSApp.isHidden,
              window.isKeyWindow, window.isVisible, !window.isMiniaturized else { restore(); return }
        tile.show(module)
    }

    @objc private func restore(_ notification: Notification? = nil) { tile.restore() }
}

/// The porcelain plate is fixed. Only the selected rail glyph moves.
@MainActor
final class DockModuleView: NSView {
    private lazy var plate = SuishouBrand.asset("DockOpen")
    private static let marks = Dictionary(uniqueKeysWithValues: NevenModule.allCases.compactMap { module -> (NevenModule, CGImage)? in
        guard let mask = SuishouBrand.asset(module.asset(selected: true))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (module, mask)
    })
    private static let blue = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [NSColor(srgbRed: 0.32, green: 0.47, blue: 1, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.18, green: 0.34, blue: 0.97, alpha: 1).cgColor] as CFArray,
        locations: nil)
    private var mark: CGImage?
    private var scale: CGFloat = 1
    private var transition: Task<Void, Never>?

    func show(_ module: NevenModule) {
        guard plate != nil, Self.blue != nil else { return }
        guard let next = Self.marks[module] else { restore(); return }
        let dock = NSApp.dockTile
        guard dock.contentView !== self || mark !== next else { return }
        transition?.cancel()
        mark = next
        if dock.contentView !== self {
            frame = NSRect(origin: .zero, size: dock.size)
            autoresizingMask = [.width, .height]
            dock.contentView = self
        }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        scale = animate ? 0.7 : 1
        dock.display()
        guard animate else { return }
        // AppKit snapshots Dock views on display(). Keep updates bounded and
        // cancel old frames immediately on rapid navigation or deactivation.
        transition = Task { @MainActor [weak self] in
            for step: CGFloat in [0.88, 1.02, 1.06, 1.03, 1] {
                do { try await Task.sleep(for: .milliseconds(26)) } catch { return }
                guard let self, !Task.isCancelled, dock.contentView === self else { return }
                self.scale = step
                dock.display()
            }
        }
    }

    func restore() {
        transition?.cancel()
        transition = nil
        mark = nil
        let dock = NSApp.dockTile
        guard dock.contentView === self else { return }
        dock.contentView = nil
        dock.display()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let blue = Self.blue else { return }
        ctx.clear(bounds)
        ctx.interpolationQuality = .high
        plate?.draw(in: bounds)
        guard let mark else { return }
        let side = min(bounds.width, bounds.height) * 0.35 * scale
        let rect = CGRect(x: bounds.midX - side/2, y: bounds.midY - side/2, width: side, height: side)
        ctx.saveGState()
        ctx.clip(to: rect, mask: mark)
        ctx.drawLinearGradient(blue, start: CGPoint(x: rect.midX, y: rect.maxY),
                               end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        ctx.restoreGState()
    }
}
