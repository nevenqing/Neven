import AppKit
import QuartzCore

/// Keep the main window's real frame and its first responder throughout the handoff.
@MainActor
final class InboxLaunchMotion: NSObject {
    private weak var window: NSWindow?
    private let tile = DockModuleView(frame: .zero)
    private var selectedModule: NevenModule?
    private var flight: NSPanel?
    private var entering = true
    private var request: (point: CGPoint, time: TimeInterval)?
    private var fading = false
    private var lastFlight: TimeInterval = -.infinity

    override init() {
        super.init()
        request = (NSEvent.mouseLocation, CACurrentMediaTime())
    }

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        settle()
        self.window = window
        let show = #selector(becameVisible(_:))
        let hide = #selector(becameHidden(_:))
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didDeminiaturizeNotification] {
            center.addObserver(self, selector: show, name: name, object: window)
        }
        for name in [NSWindow.willMiniaturizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: hide, name: name, object: window)
        }
        center.addObserver(self, selector: show, name: NSApplication.didBecomeActiveNotification, object: NSApp)
        center.addObserver(self, selector: show, name: NSApplication.didUnhideNotification, object: NSApp)
        center.addObserver(self, selector: hide, name: NSApplication.didResignActiveNotification, object: NSApp)
        center.addObserver(self, selector: hide, name: NSApplication.didHideNotification, object: NSApp)
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    func reopen() {
        request = (NSEvent.mouseLocation, CACurrentMediaTime())
        // Reopen can precede the key-window notification or follow it.
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    // Observe committed navigation, not the click. This also covers restoration,
    // shortcuts, search, and transitions that wait for a pending edit to save.
    func select(_ module: NevenModule?) {
        guard selectedModule != module else { return }
        selectedModule = module
        guard let module else { tile.restore(); return }
        guard let window, NSApp.isActive, !NSApp.isHidden, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized else { return }
        tile.show(module)
    }

    @objc private func becameVisible(_ note: Notification) { present() }
    @objc private func becameHidden(_ note: Notification) { settle() }

    private func present() {
        guard let window, NSApp.isActive, !NSApp.isHidden, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized else { return }
        let cold = entering
        entering = false
        if let selectedModule { tile.show(selectedModule) }
        guard let request else { return }
        self.request = nil
        let now = CACurrentMediaTime()
        guard now - request.time < (cold ? 5 : 1.2), now - lastFlight > 0.55,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !window.styleMask.contains(.fullScreen), window.attachedSheet == nil,
              let screen = window.screen,
              let start = DockFlight.origin(near: request.point, screen: screen.frame,
                                            visible: screen.visibleFrame) else { return }
        lastFlight = now
        let target = window.frame.intersection(screen.frame)
        guard target.width > 100, target.height > 100 else { return }
        let panel = DockFlight.makePanel(from: start, to: target, appearance: window.effectiveAppearance)
        flight = panel
        panel.orderFrontRegardless()
        // Let AppKit handle the Genie effect and already visible content on re-open.
        if cold && window.alphaValue == 1 {
            fading = true
            window.alphaValue = 0.01
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DockFlight.duration * 0.94
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.67, 0, 0.75, 1)
                window.animator().alphaValue = 1
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DockFlight.duration + 0.05) { [weak self, weak panel] in
            guard let self, self.flight === panel else { return }
            self.finishFlight()
        }
    }

    private func finishFlight() {
        if fading { window?.alphaValue = 1; fading = false }
        flight?.orderOut(nil)
        flight = nil
    }

    private func settle() {
        finishFlight()
        tile.restore()
    }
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

    func show(_ module: NevenModule?) {
        guard plate != nil, Self.blue != nil else { return }
        let next = module.flatMap { Self.marks[$0] }
        let dock = NSApp.dockTile
        guard dock.contentView !== self || mark !== next else { return }
        transition?.cancel()
        mark = next
        if dock.contentView !== self {
            frame = NSRect(origin: .zero, size: dock.size)
            autoresizingMask = [.width, .height]
            dock.contentView = self
        }
        let animate = next != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        // Draw the idle state from the same plate instead of falling back to
        // the possibly cached icon of a previous installation.
        show(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let blue = Self.blue else { return }
        ctx.clear(bounds)
        ctx.interpolationQuality = .high
        plate?.draw(in: bounds)
        // Dot diameter in the 320-unit artwork, including the Mac tile inset.
        let diameter = 61.0 / 320 * 0.971 * 0.806
        let side = min(bounds.width, bounds.height) * (mark == nil ? diameter : 0.35 * scale)
        let rect = CGRect(x: bounds.midX - side/2, y: bounds.midY - side/2, width: side, height: side)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.045), blur: side * 0.07,
                      color: NSColor(srgbRed: 0.11, green: 0.27, blue: 0.8, alpha: 0.21).cgColor)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        if let mark {
            ctx.clip(to: rect, mask: mark)
        } else {
            ctx.addEllipse(in: rect)
            ctx.clip()
        }
        ctx.drawLinearGradient(blue, start: CGPoint(x: rect.midX, y: rect.maxY),
                               end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

@MainActor
enum DockFlight {
    static let duration = 0.42

    /// Only a Dock-edge click on the destination display is a credible launch point.
    /// No accessibility privileges, screen capture or persistent pointer monitoring.
    static func origin(near p: CGPoint, screen: CGRect, visible: CGRect) -> CGPoint? {
        guard screen.contains(p) else { return nil }
        let bottom = visible.minY - screen.minY
        let left = visible.minX - screen.minX
        let right = screen.maxX - visible.maxX
        if bottom > 5, p.y < visible.minY + 12 {
            return CGPoint(x: p.x, y: screen.minY + bottom * 0.48)
        }
        if left > 5, p.x < visible.minX + 12 {
            return CGPoint(x: screen.minX + left * 0.48, y: p.y)
        }
        if right > 5, p.x > visible.maxX - 12 {
            return CGPoint(x: screen.maxX - right * 0.48, y: p.y)
        }
        if max(bottom, left, right) <= 5,
           min(p.y - screen.minY, p.x - screen.minX, screen.maxX - p.x) < 72 { return p }
        return nil
    }

    static func makePanel(from start: CGPoint, to target: CGRect, appearance: NSAppearance) -> NSPanel {
        let frame = target.union(CGRect(origin: start, size: CGSize(width: 1, height: 1)))
            .insetBy(dx: -24, dy: -24).integral
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        let root = CALayer()
        panel.contentView?.layer = root
        panel.contentView?.wantsLayer = true
        let layer = CALayer()
        layer.cornerCurve = .continuous
        layer.opacity = 0
        layer.shadowColor = NSColor.systemBlue.cgColor
        layer.shadowRadius = 9
        layer.shadowOpacity = 0.26
        layer.shadowOffset = .zero
        root.addSublayer(layer)
        let blue = NSColor(srgbRed: 0.25, green: 0.4, blue: 1, alpha: 1)
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let paper = NSColor(white: dark ? 0.13 : 0.99, alpha: 1)
        let local = CGPoint(x: start.x - frame.minX, y: start.y - frame.minY)
        let end = CGPoint(x: target.midX - frame.minX, y: target.midY - frame.minY)
        let times: [NSNumber] = [0, 0.17, 0.39, 0.58, 0.83, 1]
        func track(_ key: String, _ values: [Any]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.keyTimes = times
            animation.values = values
            animation.duration = duration
            // Keep sizes monotone even for a large window. Cubic interpolation
            // through the small initial frames can dip below zero before lift-off.
            animation.timingFunctions = [
                CAMediaTimingFunction(name: .easeIn),
                CAMediaTimingFunction(name: .linear),
                CAMediaTimingFunction(controlPoints: 0.33, 0.08, 0.68, 0.55),
                CAMediaTimingFunction(controlPoints: 0.25, 0.36, 0.62, 0.92),
                CAMediaTimingFunction(name: .easeOut)
            ]
            return animation
        }
        let centers = [0.0, 0.12, 0.53, 0.84, 0.99, 1.0].map { t in
            NSValue(point: NSPoint(x: local.x + (end.x - local.x) * t, y: local.y + (end.y - local.y) * t))
        }
        let sizes = [CGSize(width: 8, height: 8), CGSize(width: 20, height: 20), CGSize(width: 33, height: 33),
                     CGSize(width: target.width * 0.28, height: target.height * 0.28),
                     CGSize(width: target.width * 0.91, height: target.height * 0.91), target.size]
        let group = CAAnimationGroup()
        group.duration = duration
        let movement = track("position", centers)
        movement.timingFunctions = nil
        movement.calculationMode = .cubic
        group.animations = [
            movement,
            track("bounds", sizes.map { NSValue(rect: CGRect(origin: .zero, size: $0)) }),
            track("cornerRadius", [4, 10, 16.5, 38, 25, 17]),
            track("backgroundColor", [blue.cgColor, blue.cgColor, blue.cgColor, paper.cgColor, paper.cgColor, paper.cgColor]),
            track("opacity", [0.85, 1, 1, 0.58, 0.12, 0])
        ]
        layer.add(group, forKey: "open")
        return panel
    }
}
