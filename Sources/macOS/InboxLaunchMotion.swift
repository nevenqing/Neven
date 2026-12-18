import AppKit
import QuartzCore

/// Keep the main window's real frame and its first responder throughout the handoff.
@MainActor
final class InboxLaunchMotion: NSObject {
    private weak var window: NSWindow?
    private lazy var lifted = SuishouBrand.asset("DockOpen")
    private let tile = NSImageView(frame: .zero)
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

    @objc private func becameVisible(_ note: Notification) { present() }
    @objc private func becameHidden(_ note: Notification) { settle() }

    private func present() {
        guard let window, NSApp.isActive, !NSApp.isHidden, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized else { return }
        let cold = entering
        entering = false
        if NSApp.dockTile.contentView !== tile, let lifted {
            tile.frame = NSRect(origin: .zero, size: NSApp.dockTile.size)
            tile.autoresizingMask = [.width, .height]
            tile.imageScaling = .scaleProportionallyUpOrDown
            tile.image = lifted
            NSApp.dockTile.contentView = tile
            NSApp.dockTile.display()
        }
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
        if NSApp.dockTile.contentView === tile {
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.display()
        }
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
