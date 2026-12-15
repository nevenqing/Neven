import AppKit
import SwiftUI
import SceneKit

enum FlowHit: Hashable {
    case node(FlowEndpoint), period(Int), restart, pause, theme, info, back, hub
}

extension FlowLayout {
    func tab(_ index: Int) -> R {
        let w = tabs.width / F(flowPeriods.count)
        return R(x: tabs.minX + F(index)*w, y: tabs.minY, width: w, height: tabs.height)
    }
    func bounds(for hit: FlowHit) -> R {
        switch hit {
        case .node(.source(let s)): source(s)
        case .node(.destination(let d)): destination(d)
        case .period(let i): tab(i)
        case .restart: replay
        case .pause: pause
        case .theme: theme
        case .back: back
        case .info: center(info, 34, 34)
        case .hub: center(hub, 150*unit, 160*unit)
        }
    }
    func viewBox(_ hit: FlowHit) -> R {
        bounds(for: hit).applying(CGAffineTransform(scaleX: zoom, y: zoom))
    }
}

extension FlowFrame {
    var controls: [FlowHit] {
        var items: [FlowHit] = [.back] + flowPeriods.indices.map { .period($0) }
        if intro { items.append(.pause) }
        items += [.restart, .theme]
        items += FlowSource.allCases.map { .node(.source($0)) }
        items.append(.hub)
        items += FlowDestination.allCases.map { .node(.destination($0)) }
        items.append(.info)
        return items
    }

    func label(_ hit: FlowHit) -> String {
        switch hit {
        case .node(.source(let s)): return s.name + "，" + num(amount(s)) + " 条"
        case .node(.destination(let d)): return d.meaning + "，" + d.caption(amount(d))
        case .period(let i): return flowPeriods[i] + (i == period ? "，已选中" : "")
        case .restart: return intro ? "跳过演示" : "重播演示"
        case .pause: return reduced ? "下一幕" : paused ? "继续播放" : "暂停播放"
        case .theme: return dark ? "切换浅色" : "切换深色"
        case .info: return "统计说明"
        case .back: return "返回"
        case .hub: return intro ? "跳过演示" : "Neven，" + values.summary + "，重播演示"
        }
    }

    func hit(_ p: P) -> FlowHit? {
        controls.first { layout.viewBox($0).contains(p) }
    }
}

private struct FlowDetails: View {
    let endpoint: FlowEndpoint
    let period: Int
    let rows: [FlowRow]
    let open: (FlowLink) -> Void
    @State private var filter = -1

    private var visible: [FlowRow] {
        guard filter >= 0, case .source(let s) = endpoint else { return rows }
        return rows.filter { $0.origins.contains(s.methods[filter].origin) }
    }

    private func rowLabel(_ item: FlowRow) -> String {
        if case .destination = endpoint {
            let names = item.sources.map(\.name)
            return names.isEmpty ? (item.destination == .diary ? "补记" : "来源未标记") : names.joined(separator: "、")
        }
        return item.destination.name
    }

    var body: some View {
        let data = visible
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(endpoint.name).font(.headline)
                Spacer()
                Text(flowPeriods[period] + " · " + num(data.count) + " 条")
                    .foregroundStyle(.secondary).font(.callout)
            }
            if case .source(let s) = endpoint, s.methods.count > 1 {
                Picker("方式", selection: $filter) {
                    Text("全部方式").tag(-1)
                    ForEach(s.methods.indices, id: \.self) { i in
                        let m = s.methods[i]
                        Label(m.title + "  " + num(rows.filter { $0.origins.contains(m.origin) }.count),
                              systemImage: m.icon).tag(i)
                    }
                }.labelsHidden().frame(maxWidth: .infinity)
            }
            Divider()
            if data.isEmpty {
                Text("这段时间没有对应记录").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 74)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(data) { item in
                            FlowDetailLine(item: item, subtitle: rowLabel(item), open: open)
                        }
                    }.padding(.trailing, 4)
                }.frame(height: min(310, CGFloat(data.count) * 70))
            }
        }
        .padding(16).frame(width: 338)
    }
}

private struct FlowDetailLine: View {
    let item: FlowRow
    let subtitle: String
    let open: (FlowLink) -> Void
    @State private var hovered = false

    var body: some View {
        Button { open(item.id.link) } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: item.destination.icon)
                    .foregroundStyle(Color(nsColor: col(item.destination.tone))).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 7) {
                        Text(item.date, style: .date)
                        Text(subtitle)
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(8).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(.primary.opacity(hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { hovered = $0 }
    }
}

private struct FlowExplanation: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("关于" + flowTitle).font(.headline)
            Text("按创建日期统计当前记录，日记按写入的日期统计。通过剪贴板保存的内容计入对应的 Mac 或 iPhone。")
            Text("一条日记内容可以来自微信和飞书。左侧分别计算各来源的条数，右侧同一天只算一次。手动补记和没有来源的记录只计入右侧。")
            Text("演示使用虚构内容，不会新增或更改记录。").foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).padding(18).frame(width: 305)
    }
}

final class FlowGlass: SCNView {
    override func hitTest(_ point: P) -> NSView? { nil }
}

// Keep native targeting, focus rings and VoiceOver. The canvas paints each
// control once underneath the transparent SceneKit overlay.
private final class FlowButton: NSButton {
    var hit: FlowHit = .back
    override func draw(_ dirtyRect: R) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

final class FlowBoard: NSView, NSPopoverDelegate {
    let models = FlowModels()
    let glass = FlowGlass(frame: .zero, options: nil)
    var onReturn: (() -> Void)?
    var onOpen: ((FlowLink) -> Void)?
    var f = FlowFrame()
    var ticker: Timer?
    var pop: NSPopover?
    private var buttons = [FlowHit: FlowButton]()
    private var previous = CACurrentMediaTime()
    private var tracking: NSTrackingArea?
    private var stopped = false
    private var storyPreference: UserDefaults?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: R) {
        super.init(frame: frame)
        f.layout = FlowLayout(frame.size)
        f.dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        f.reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        wantsLayer = true
        glass.backgroundColor = .clear
        glass.wantsLayer = true
        glass.layer?.isOpaque = false
        glass.layer?.backgroundColor = C.clear.cgColor
        glass.antialiasingMode = .multisampling4X
        glass.preferredFramesPerSecond = 30
        glass.scene = models.scene
        glass.pointOfView = models.camera
        glass.isPlaying = false
        glass.rendersContinuously = false
        glass.setAccessibilityElement(false)
        addSubview(glass)
        for hit in f.controls + [.pause] {
            let button = FlowButton(title: f.label(hit), target: self, action: #selector(activate(_:)))
            button.hit = hit
            button.setAccessibilityLabel(f.label(hit))
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            if hit == .back { button.setAccessibilityIdentifier("contextFlowBack") }
            addSubview(button)
            buttons[hit] = button
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(motionChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        render()
    }
    required init?(coder: NSCoder) { nil }

    @objc private func activate(_ sender: FlowButton) { performHit(sender.hit) }

    override func layout() {
        super.layout()
        f.layout = FlowLayout(bounds.size)
        glass.frame = bounds
        for (hit, button) in buttons { button.frame = f.layout.viewBox(hit) }
        render()
    }

    func shutdown() {
        stopped = true
        ticker?.invalidate()
        ticker = nil
        onReturn = nil
        onOpen = nil
        pop?.delegate = nil
        pop?.close()
        pop = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func draw(_ dirtyRect: R) {
        let k = f.layout.zoom
        flowCtx.scaleBy(x: k, y: k)
        f.draw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func display(_ stats: FlowStatistics) {
        guard !stopped, !f.loaded || f.stats != stats else { return }
        pop?.performClose(nil)
        f.stats = stats
        f.loaded = true
        render()
    }

    private func render(updatingLabels: Bool = true) {
        if updatingLabels {
            for (hit, button) in buttons {
                button.isHidden = hit == .pause && !f.intro
                let label = f.label(hit)
                if button.title != label {
                    button.title = label
                    button.setAccessibilityLabel(label)
                }
            }
        }
        models.layout(f)
        glass.needsDisplay = true
        needsDisplay = true
        startIfVisible()
    }

    func playIntroIfNeeded(defaults: UserDefaults = .standard) {
        storyPreference = defaults
        if !f.reduced && !defaults.bool(forKey: FlowStory.seenKey) { f.time = 0 }
        render()
    }

    private func finish() {
        f.time = FlowStory.duration
        f.paused = false
        storyPreference?.set(true, forKey: FlowStory.seenKey)
    }

    @objc private func motionChanged() {
        f.reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if f.reduced && f.intro { finish() }
        render()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            nc.removeObserver(self, name: name, object: nil)
            if let window { nc.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: window) }
        }
        startIfVisible()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, self.onReturn != nil else { return }
            window.makeFirstResponder(self)
            self.startIfVisible()
        }
    }

    @objc private func visibilityChanged(_ notice: Notification) {
        if notice.name == NSWindow.willCloseNotification {
            ticker?.invalidate()
            ticker = nil
            return
        }
        if notice.name == NSWindow.didResignKeyNotification && pop == nil { highlight(nil) }
        startIfVisible()
    }

    private func startIfVisible() {
        guard !stopped, f.active, let w = window, w.isKeyWindow, w.occlusionState.contains(.visible), !w.isMiniaturized else {
            ticker?.invalidate()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        previous = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 30.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let playing = f.intro
        f.advance(min(now - previous, 0.10))
        previous = now
        if playing && !f.intro { finish() }
        render(updatingLabels: playing != f.intro)
    }

    func highlight(_ h: FlowEndpoint?) {
        guard !f.intro, f.hover != h else { return }
        f.setFocus(h)
        render()
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) { if pop == nil { highlight(nil) } }
    override func mouseMoved(with e: NSEvent) {
        guard pop == nil, !f.intro else { return }
        if case .node(let endpoint) = f.hit(convert(e.locationInWindow, from: nil)) { highlight(endpoint) }
        else { highlight(nil) }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let h = f.hit(point) { performHit(h) }
        else if point.y < 70 { window?.performDrag(with: event) }
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 125, 126, 123, 124:
            if f.intro { finish() }
            var right = false
            var index = -1
            switch f.hover {
            case .destination(let d): right = true; index = d.rawValue
            case .source(let s): index = s.rawValue
            case nil: break
            }
            if e.keyCode == 123 || e.keyCode == 124 { right = e.keyCode == 124; index = max(0, index) }
            if e.keyCode == 125 { index += 1 }
            if e.keyCode == 126 { index = max(0, index) - 1 }
            if right {
                let items = FlowDestination.allCases
                highlight(.destination(items[(index + items.count) % items.count]))
            } else {
                let items = FlowSource.allCases
                highlight(.source(items[(index + items.count) % items.count]))
            }
        case 36:
            if let endpoint = f.hover { performHit(.node(endpoint)) }
        case 53:
            if let pop { pop.performClose(self) }
            else if f.intro { performHit(.restart) }
            else { onReturn?() }
        default:
            switch e.charactersIgnoringModifiers {
            case " ": performHit(f.intro ? .pause : .restart)
            case "r": performHit(.restart)
            case "d": performHit(.theme)
            case "1", "2", "3", "4": performHit(.period(Int(e.charactersIgnoringModifiers!)! - 1))
            default: super.keyDown(with: e)
            }
        }
    }

    func performHit(_ hit: FlowHit) {
        pop?.performClose(self)
        f.setFocus(nil)
        switch hit {
        case .back:
            onReturn?()
            return
        case .period(let i):
            if f.intro { finish() }
            f.period = i
            storyPreference?.set(i, forKey: "flow.period")
        case .restart, .hub:
            if f.intro { finish() }
            else {
                f.time = f.reduced ? FlowStory.voice.length * 0.8 : 0
                f.paused = false
            }
        case .pause:
            guard f.intro else { return }
            if f.reduced {
                if let i = f.scene?.rawValue, let scene = FlowStory(rawValue: i+1) {
                    f.time = scene.start + scene.length * 0.8
                } else { finish() }
            } else { f.paused.toggle() }
        case .theme: f.dark.toggle()
        case .info:
            if f.intro { finish() }
            show(FlowExplanation(), at: hit, edge: .minY)
        case .node(let endpoint):
            if f.intro { finish() }
            f.setFocus(endpoint)
            let rows = f.stats.library.history(endpoint, period: f.period)
            let detail = FlowDetails(endpoint: endpoint, period: f.period, rows: rows) { [weak self] link in
                self?.pop?.performClose(nil)
                self?.onOpen?(link)
            }
            let side: NSRectEdge
            switch endpoint {
            case .source: side = .maxX
            case .destination: side = .minX
            }
            show(detail, at: hit, edge: side)
        }
        render()
    }

    private func show<V: View>(_ content: V, at hit: FlowHit, edge: NSRectEdge) {
        guard window?.isVisible == true else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !f.reduced
        popover.delegate = self
        popover.appearance = NSAppearance(named: f.dark ? .darkAqua : .aqua)
        popover.contentViewController = NSHostingController(rootView: content)
        pop = popover
        popover.show(relativeTo: f.layout.viewBox(hit), of: self, preferredEdge: edge)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, pop === closed else { return }
        pop = nil
        highlight(nil)
    }
}
