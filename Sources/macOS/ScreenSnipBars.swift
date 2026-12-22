import SwiftUI

enum SnipMode: String, CaseIterable {
    case still = "截图", scroll = "滚动截图", record = "录屏"
    var symbol: String {
        switch self {
        case .still: "viewfinder"
        case .scroll: "arrow.up.and.down.text.horizontal"
        case .record: "record.circle"
        }
    }
}

private struct SnipButton: View {
    let title: String
    let icon: String
    var active = false
    var tint: Color = .primary
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if icon == SnipTool.text.icon {
                    Text(verbatim: "T").font(.system(size: 18, weight: .semibold, design: .serif))
                } else {
                    Image(systemName: icon).font(.system(size: 15, weight: .medium))
                }
            }
                .foregroundStyle(active ? Color.blue : tint)
                .frame(width: 31, height: 31)
                .background(active ? Color.blue.opacity(0.15) : hover ? Color.primary.opacity(0.09) : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .snipHint(title)
        .accessibilityLabel(title)
        .onHover { hover = $0 }
    }
}

extension View {
    func snipHint(_ text: String) -> some View {
        background(SnipHint(text: text)).accessibilityHint(text)
    }

    func snipPlate(radius: CGFloat = 13) -> some View {
        self.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.82))
                }
        }
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false) }
            .shadow(color: Color.black.opacity(0.16), radius: 6, y: 2)
            .padding(9)
            .fixedSize()
    }
}

// Regular system tips can sit behind the screen-saver-level selection panels.
// Track each button without intercepting its clicks and draw in the same panel.
struct SnipHint: NSViewRepresentable {
    let text: String

    final class Anchor: NSView {
        var text = "" { didSet { if oldValue != text { refresh() } } }
        private var area: NSTrackingArea?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                          owner: self)
            addTrackingArea(tracking)
            area = tracking
        }
        func refresh() {
            // Use AppKit for the small live HUD and the review window. A
            // separate floating tooltip window could appear in a recording.
            toolTip = usesOverlay ? nil : text
        }
        private var usesOverlay: Bool {
            guard let panel = window as? SnipPanel else { return false }
            return panel.controls == nil && panel.frame.height > 200
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }
        override func viewWillMove(toWindow window: NSWindow?) {
            (self.window as? SnipPanel)?.dismissHint(from: self)
            super.viewWillMove(toWindow: window)
        }
        override func mouseEntered(with event: NSEvent) {
            guard usesOverlay, NSEvent.pressedMouseButtons == 0 else { return }
            (window as? SnipPanel)?.scheduleHint(from: self)
        }
        override func mouseExited(with event: NSEvent) {
            (window as? SnipPanel)?.dismissHint(from: self)
        }
    }

    final class Bubble: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView: Anchor, context: Context) { nsView.text = text }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Anchor, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct SnipModesBar: View {
    @ObservedObject var session: SnipSession
    @Namespace private var animation
    @State private var hover: SnipMode?
    var body: some View {
        HStack(spacing: 2) {
            SnipGrip().frame(width: 20, height: 30).snipHint("拖动模式栏")
            ForEach(SnipMode.allCases, id: \.self) { mode in
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { session.change(mode) }
                } label: {
                    Label(mode.rawValue, systemImage: mode.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 13).frame(height: 30)
                        .foregroundStyle(session.mode == mode ? Color.white : Color.primary.opacity(0.90))
                        .background {
                            if session.mode == mode {
                                RoundedRectangle(cornerRadius: 8).fill(Color.blue).shadow(color: .black.opacity(0.12), radius: 1)
                                    .matchedGeometryEffect(id: "mode", in: animation)
                            } else if hover == mode {
                                RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.08))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in hover = inside ? mode : (hover == mode ? nil : hover) }
                .snipHint(mode.rawValue + "  " + (mode == .still ? "1" : mode == .scroll ? "2" : "3"))
                .accessibilityAddTraits(session.mode == mode ? .isSelected : [])
            }
        }
        .padding(5).snipPlate()
    }
}

struct SnipFormat: View {
    @Binding var gif: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach([false, true], id: \.self) { value in
                Button {
                    withAnimation(.easeOut(duration: 0.13)) { gif = value }
                } label: {
                    Text(value ? "GIF" : "MP4")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 23)
                        .background {
                            if gif == value {
                                RoundedRectangle(cornerRadius: 6).fill(.background)
                                    .shadow(color: .black.opacity(0.13), radius: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .snipHint(value ? "无声 GIF 动图" : "MP4 视频")
                    .accessibilityAddTraits(gif == value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

enum SnipDestination: String, CaseIterable {
    case task = "任务", collection = "收藏", note = "笔记"
    var symbol: String {
        switch self {
        case .task: "checkmark.square"
        case .collection: "bookmark"
        case .note: "note.text"
        }
    }
}

struct SnipToolsBar: View {
    @State private var choosingDestination = false
    @ObservedObject var session: SnipSession
    var body: some View {
        HStack(spacing: 0) {
            SnipGrip(onMove: session.rememberToolsPosition)
                .frame(width: 20, height: 32).padding(.leading, 4)
                .snipHint("拖动工具栏")
            tools
        }
        .snipPlate()
    }

    private var tools: some View {
        Group {
            switch session.mode {
            case .still:
                HStack(spacing: 2) {
                    ForEach(SnipTool.allCases, id: \.self) { item in
                        SnipButton(title: item.rawValue, icon: item.icon, active: session.tool == item) {
                            session.canvas?.commitText()
                            session.tool = session.tool == item ? nil : item
                            session.refocus()
                        }
                    }
                    Divider().frame(height: 18)
                    SnipButton(title: "提取文字", icon: "text.viewfinder", action: session.ocr)
                    SnipButton(title: "贴到屏幕", icon: "pin", action: session.pin)
                    Divider().frame(height: 18)
                    SnipButton(title: "撤销 ⌘Z", icon: "arrow.uturn.backward") { session.canvas?.undo() }
                    SnipButton(title: "存入任务、收藏或笔记", icon: "tray.and.arrow.down") {
                        choosingDestination = true
                    }
                    SnipButton(title: "保存 ⌘S", icon: "arrow.down.to.line", action: session.save)
                    SnipButton(title: "取消 Esc", icon: "xmark", action: session.cancel)
                    SnipButton(title: "完成并复制 ↩", icon: "checkmark", tint: .blue, action: session.copy)
                }
                .padding(5)
                .opacity(session.recognizing || choosingDestination ? 0 : 1)
                .allowsHitTesting(!session.busy && !choosingDestination)
                .accessibilityHidden(session.recognizing || choosingDestination)
                .overlay {
                    if choosingDestination && !session.recognizing {
                        HStack(spacing: 16) {
                            SnipButton(title: "返回截图工具", icon: "chevron.left") {
                                choosingDestination = false
                                session.refocus()
                            }
                            Text(session.busy ? "存入中…" : "存入").foregroundStyle(.secondary)
                            ForEach(SnipDestination.allCases, id: \.self) { destination in
                                Button {
                                    session.fileScreenshot(destination)
                                } label: {
                                    Label(destination.rawValue, systemImage: destination.symbol)
                                        .padding(6).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .snipHint("将截图存入" + destination.rawValue)
                            }
                        }.disabled(session.busy)
                    } else if session.recognizing {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在提取文字…").font(.system(size: 13))
                            Spacer()
                            Button("取消识别", action: session.cancelRecognition)
                                .controlSize(.small)
                        }.padding(.horizontal, 12)
                    }
                }
            case .scroll:
                HStack(spacing: 12) {
                    Button("手动滚动") { session.startScroll(automatic: false) }
                        .snipHint("在选区内向下滚动，回车完成")
                    Button("自动滚动") { session.startScroll(automatic: true) }.buttonStyle(.borderedProminent)
                        .snipHint("自动向下滚动并拼接长图")
                    SnipButton(title: "取消", icon: "xmark", action: session.cancel)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
            case .record:
                VStack(spacing: 12) {
                    Button(action: session.record) {
                        Label("开始录制", systemImage: "record.circle").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 34)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).snipHint("开始录制选区 ↩")
                    HStack {
                        Text("格式").foregroundStyle(.primary.opacity(0.76))
                        Spacer()
                        SnipFormat(gif: $session.options.gif).frame(width: 154)
                    }
                    Divider()
                    HStack(spacing: 5) {
                        if !session.options.gif {
                            toggle("系统声音", icon: "speaker.wave.2", muted: "speaker.slash", value: $session.options.systemAudio)
                            if #available(macOS 15, *) {
                                toggle("麦克风", icon: "mic", muted: "mic.slash", value: $session.options.microphone)
                            }
                        }
                        if #available(macOS 15, *) {
                            toggle("点击动效", icon: "cursorarrow.click.2", muted: "cursorarrow", value: $session.options.clicks)
                        }
                        Spacer(minLength: 0)
                        SnipButton(title: "取消 Esc", icon: "xmark", action: session.cancel)
                    }
                }
                .frame(width: 260)
                .padding(14)
            }
        }
    }

    private func toggle(_ title: String, icon: String, muted: String, value: Binding<Bool>) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            VStack(spacing: 5) {
                Image(systemName: value.wrappedValue ? icon : muted).font(.system(size: 16))
                Text(title).font(.system(size: 11))
            }
            .frame(width: 65, height: 42)
            .foregroundStyle(value.wrappedValue ? Color.blue : .primary.opacity(0.76))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(value.wrappedValue ? "已打开" : "已关闭")
            .snipHint((value.wrappedValue ? "关闭" : "开启") + title)
    }
}

struct SnipRunningBar: View {
    @ObservedObject var session: SnipSession
    var body: some View {
        HStack(spacing: 8) {
            SnipGrip().frame(width: 16, height: 26).help("拖动控制条")
            if session.mode == .scroll {
                if let preview = session.preview {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(width: 46, height: 74)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.progress).font(.system(size: 12, weight: .medium)).lineLimit(2)
                    Text(session.scrollHeight == 0 ? "准备中…" : "已截取 \(session.scrollHeight) px")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.frame(width: 155, alignment: .leading)
                Button("完成", action: session.finishScroll)
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .help("完成拼接并编辑 ↩")
                    .disabled(session.scrollHeight == 0 || session.stopping)
            } else {
                Text(session.options.gif ? "GIF" : "MP4")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                Circle().fill(session.paused ? Color.orange : Color.red).frame(width: 8, height: 8)
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let time = max(0, Int((session.pausedAt ?? context.date).timeIntervalSince(session.started) - session.pauseDuration))
                    Text(session.busy ? (session.stopping ? "处理中" : "准备中") : String(format: "%02d:%02d", time/60, time%60))
                        .font(.system(size: 14, weight: .medium).monospacedDigit()).frame(minWidth: 54)
                }
                SnipButton(title: session.paused ? "继续" : "暂停", icon: session.paused ? "play.fill" : "pause.fill",
                           action: session.pause).disabled(session.busy)
                SnipButton(title: "停止录制 ↩", icon: "stop.fill", tint: .red) { session.stopRecording(discard: false) }
                    .disabled(session.busy)
            }
            Divider().frame(height: 18)
            SnipButton(title: "放弃本次采集", icon: "xmark", action: session.cancel)
                .disabled(session.stopping || (session.mode == .record && session.busy))
        }
        .padding(.horizontal, 8).padding(.vertical, 6).snipPlate()
    }
}

struct SnipGrip: NSViewRepresentable {
    var onMove: ((CGPoint) -> Void)? = nil
    final class Handle: NSImageView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        var onMove: ((CGPoint) -> Void)?
        private weak var bar: NSView?
        private var original = CGRect.zero
        private var start = CGPoint.zero

        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? SnipPanel, let root = panel.contentView else { return }
            if panel.controls != nil { panel.performDrag(with: event); return }
            // Only move the hosting view inside the screen-sized picker.
            var host: NSView = self
            while let parent = host.superview, parent !== root { host = parent }
            guard host.superview === root else { return }
            bar = host
            start = root.convert(event.locationInWindow, from: nil)
            original = host.frame
            NSCursor.closedHand.set()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let bar, let root = bar.superview else { return }
            let p = root.convert(event.locationInWindow, from: nil)
            let frame = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
                .snipClamped(to: root.bounds.insetBy(dx: 4, dy: 4))
            bar.setFrameOrigin(frame.origin)
            onMove?(frame.origin)
            NSCursor.closedHand.set()
        }

        override func mouseUp(with event: NSEvent) {
            bar = nil
            NSCursor.openHand.set()
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.image = NSImage(systemSymbolName: "circle.grid.2x2.fill", accessibilityDescription: "拖动控制条")
        view.contentTintColor = .secondaryLabelColor
        view.onMove = onMove
        return view
    }
    func updateNSView(_ nsView: Handle, context: Context) { nsView.onMove = onMove }
}

// These commands stay reachable after a click in another app or on another display.
struct SnipFileCommands: View {
    @ObservedObject private var controller = SnipController.shared
    var body: some View {
        Button("截图与录屏…") { controller.begin() }
        if let session = controller.session { SnipLiveCommands(session: session) }
    }
}

private struct SnipLiveCommands: View {
    @ObservedObject var session: SnipSession
    var body: some View {
        if session.hud != nil {
            if session.mode == .record {
                Button(session.paused ? "继续录制" : "暂停录制", action: session.pause).disabled(session.busy)
            }
            Button(session.mode == .record ? "停止录制" : "完成滚动截图", action: session.finishLive)
                .disabled(session.stopping || (session.mode == .record ? session.busy : session.scrollHeight == 0))
            Button("取消采集", action: session.cancel).disabled(session.stopping)
        }
    }
}
