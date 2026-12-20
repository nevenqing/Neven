import AppKit
import SwiftUI
import AVKit
import UniformTypeIdentifiers

@MainActor
final class SnipPin: NSView {
    private static var panels = [SnipPanel]()
    private let photo: CGImage
    private let natural: CGSize

    static func show(_ image: CGImage, rect: CGRect, screen: NSScreen) {
        let bounds = screen.visibleFrame
        let size = rect.size
        let ratio = min(1, bounds.width / size.width, bounds.height / size.height)
        let frame = CGRect(origin: rect.origin, size: CGSize(width: size.width * ratio, height: size.height * ratio))
        let panel = SnipPanel(frame: frame.snipClamped(to: bounds))
        let view = SnipPin(image, size: size)
        panel.contentView = view
        panel.level = .floating
        panel.hasShadow = true
        panels.append(panel)
        panel.orderFrontRegardless()
    }

    private init(_ image: CGImage, size: CGSize) {
        photo = image
        natural = size
        super.init(frame: CGRect(origin: .zero, size: size))
        toolTip = "拖动移动 · 滚轮缩放 · 双击还原 · 右键更多"
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { photo.snipDraw(bounds) }

    private func resize(_ factor: CGFloat) {
        guard let window, let screen = window.screen else { return }
        let size = CGSize(width: natural.width * factor, height: natural.height * factor)
        let frame = CGRect(x: window.frame.midX-size.width/2, y: window.frame.midY-size.height/2,
                           width: size.width, height: size.height)
        let maxX = screen.visibleFrame.maxX-32, minX = screen.visibleFrame.minX+32-size.width
        let maxY = screen.visibleFrame.maxY-32, minY = screen.visibleFrame.minY+32-size.height
        window.setFrame(CGRect(origin: CGPoint(x: max(minX, min(frame.minX, maxX)), y: max(minY, min(frame.minY, maxY))),
                               size: size), display: true)
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { resize(1) }
        else { window?.performDrag(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.006 : 0.1)
        resize(max(0.05, min(5, bounds.width / natural.width * exp(delta))))
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("复制图片", #selector(copyPhoto)), ("保存图片…", #selector(savePhoto)),
                                ("还原大小", #selector(resetSize)), ("关闭贴图", #selector(removePin))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }
    @objc private func copyPhoto() {
        do {
            let data = try SnipImage.png(photo)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(data, forType: .png)
        } catch { SnipSession.alert(error.localizedDescription) }
    }
    @objc private func savePhoto() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.png]
        save.nameFieldStringValue = SnipSession.filename("截图") + ".png"
        if save.runModal() == .OK, let url = save.url {
            do { try SnipImage.png(photo).write(to: url, options: .atomic) }
            catch { SnipSession.alert(error.localizedDescription) }
        }
    }
    @objc private func resetSize() { resize(1) }
    @objc private func removePin() {
        window?.orderOut(nil)
        Self.panels.removeAll { $0.contentView === self }
    }
}

@MainActor
private final class SnipResultPanel: NSPanel, NSWindowDelegate {
    var dismiss: (() -> Void)?
    var canClose = true
    init(title: String, size: CGSize, overlay: Bool = false) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: overlay ? [.titled, .closable, .resizable, .nonactivatingPanel] : [.titled, .closable, .resizable],
                   backing: .buffered, defer: false)
        self.title = title
        delegate = self
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        minSize = CGSize(width: min(480, size.width), height: min(320, size.height))
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        center()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose }
    func windowWillClose(_ notification: Notification) { dismiss?(); dismiss = nil }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    func present() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }
}

struct SnipTextPanel: View {
    final class Document: ObservableObject {
        @Published var text = ""
        @Published var complete = false
    }

    @ObservedObject var document: Document
    private var text: String { document.text }
    let back: () -> Void
    let done: () -> Void
    @State private var selection: String = ""

    @MainActor static func show(_ document: Document, anchor: CGRect, screen: NSScreen, back: @escaping () -> Void, done: @escaping () -> Void) -> NSPanel {
        let panel = SnipResultPanel(title: "提取文字", size: CGSize(width: 372, height: 365), overlay: true)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.animationBehavior = .none
        panel.dismiss = back
        panel.contentView = NSHostingView(rootView: Self(document: document, back: { [weak panel] in panel?.close() }, done: done))
        let safe = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        panel.setFrame(placement(size: panel.frame.size, anchor: anchor, safe: safe), display: false)
        panel.makeKeyAndOrderFront(nil)
        return panel
    }

    static func placement(size: CGSize, anchor: CGRect, safe: CGRect) -> CGRect {
        let w = size.width, h = size.height
        let right = safe.maxX - anchor.maxX, left = anchor.minX - safe.minX
        var x = anchor.maxX + 10, y = anchor.maxY - h
        if right < w + 10 {
            if left >= w + 10 { x = anchor.minX - w - 10 }
            else if anchor.minY - safe.minY >= h + 10 { x = anchor.minX; y = anchor.minY - h - 10 }
            else if safe.maxY - anchor.maxY >= h + 10 { x = anchor.minX; y = anchor.maxY + 10 }
            else { x = right >= left ? safe.maxX - w : safe.minX }
        }
        return CGRect(x: x, y: y, width: w, height: h).snipClamped(to: safe)
    }

    var body: some View {
        VStack(spacing: 12) {
            TextArea(text: $document.text, selected: $selection, editable: document.complete)
                .id(document.complete)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false))
            HStack {
                Button("返回截图", action: back)
                Spacer()
                Text(document.complete ? "可编辑 · \(text.count) 字" : "正在提取后续文字…")
                    .foregroundStyle(.secondary).font(.caption)
                Button(selection.isEmpty ? "复制全文" : "复制选中内容") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(selection.isEmpty ? text : selection, forType: .string) { done() }
                    else { SnipSession.alert("复制失败，请重试。") }
                }.disabled(text.isEmpty || !document.complete).keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }

    private struct TextArea: NSViewRepresentable {
        @Binding var text: String
        @Binding var selected: String
        let editable: Bool
        private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

        final class Coordinator: NSObject, NSTextViewDelegate {
            let text: Binding<String>
            let selection: Binding<String>
            init(_ text: Binding<String>, _ selection: Binding<String>) {
                self.text = text
                self.selection = selection
            }
            func textDidChange(_ notification: Notification) {
                guard let view = notification.object as? NSTextView else { return }
                text.wrappedValue = view.string
                updateSelection(view)
            }
            func textViewDidChangeSelection(_ notification: Notification) {
                guard let view = notification.object as? NSTextView else { return }
                updateSelection(view)
            }
            private func updateSelection(_ view: NSTextView) {
                let range = view.selectedRange()
                let value = view.string as NSString
                selection.wrappedValue = range.length > 0 && NSMaxRange(range) <= value.length
                    ? value.substring(with: range) : ""
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator($text, $selected) }
        func makeNSView(context: Context) -> NSScrollView {
            let scroll = NSTextView.scrollableTextView()
            if let view = scroll.documentView as? NSTextView {
                view.textContainerInset = NSSize(width: 12, height: 12)
                view.isEditable = editable
                view.isSelectable = editable
                view.isRichText = false
                view.allowsUndo = true
                view.isAutomaticSpellingCorrectionEnabled = false
                view.isAutomaticQuoteSubstitutionEnabled = false
                view.isAutomaticDashSubstitutionEnabled = false
                view.isAutomaticTextReplacementEnabled = false
                let rich = NSMutableAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
                Self.links?.enumerateMatches(in: text, range: NSRange(location: 0, length: rich.length)) { result, _, _ in
                    guard let result, let url = result.url, ["http","https"].contains(url.scheme?.lowercased() ?? "") else { return }
                    rich.addAttribute(.link, value: url, range: result.range)
                }
                view.textStorage?.setAttributedString(rich)
                view.setSelectedRange(NSRange(location: 0, length: 0))
                view.delegate = context.coordinator
            }
            return scroll
        }
        func updateNSView(_ nsView: NSScrollView, context: Context) {}
    }
}

struct SnipReview: View {
    let url: URL
    let seconds: Double
    let player: AVPlayer
    let done: () -> Void
    let lock: (Bool) -> Void
    @State var gif: Bool
    @State var start: Double = 0
    @State var end: Double
    @State private var working = false
    @State private var fraction = 0.0
    @State private var error = ""
    @State private var loop: Any?

    @MainActor static func show(url: URL, seconds: Double, gif: Bool, done: @escaping () -> Void) -> NSPanel {
        let panel = SnipResultPanel(title: "录屏预览", size: CGSize(width: 680, height: 495))
        let player = AVPlayer(url: url)
        let finish = { player.pause(); done() }
        panel.dismiss = finish
        panel.contentView = NSHostingView(rootView: Self(url: url, seconds: seconds, player: player, done: finish,
                                                         lock: { [weak panel] in panel?.canClose = !$0 }, gif: gif, end: seconds))
        panel.present()
        return panel
    }

    private struct Player: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.controlsStyle = .floating
            view.player = player
            return view
        }
        func updateNSView(_ view: AVPlayerView, context: Context) {}
    }

    private var range: CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
    }
    var body: some View {
        VStack(spacing: 12) {
            Player(player: player).background(Color.black).clipShape(RoundedRectangle(cornerRadius: 9))
            HStack {
                Text(String(format: "%.1fs", start)).monospacedDigit().frame(width: 58)
                GeometryReader { geo in
                    let width = max(1, geo.size.width-14)
                    let left = width * start / seconds, right = width * end / seconds
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(height: 6)
                        Capsule().fill(.blue).frame(width: max(0,right-left), height: 6).offset(x: left+7)
                        handle(left, width, first: true)
                        handle(right, width, first: false)
                    }.frame(height: 24).coordinateSpace(name: "trim")
                }.frame(height: 24)
                Text(String(format: "%.1fs", end)).monospacedDigit().frame(width: 58)
            }.help("拖动两端裁剪")
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
            HStack(spacing: 12) {
                Button("放弃", role: .destructive, action: done)
                SnipFormat(gif: $gif).frame(width: 124)
                Text(String(format: "%.1f 秒", end-start)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if working {
                    if gif { ProgressView(value: fraction).frame(width: 72).controlSize(.small) }
                    else { ProgressView().controlSize(.small) }
                }
                Button("保存…") { export(copy: false) }
                Button("复制") { export(copy: true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).disabled(working)
        .onAppear {
            player.isMuted = gif
            player.play()
            loop = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem,
                                                           queue: .main) { _ in
                player.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero)
                if gif { player.play() }
            }
        }
        .onChange(of: gif) { _, value in player.isMuted = value; player.play() }
        .onDisappear {
            if let loop { NotificationCenter.default.removeObserver(loop) }
            player.pause()
        }
    }

    private func handle(_ x: CGFloat, _ width: CGFloat, first: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(.blue).frame(width: 14, height: 23)
            .overlay { Capsule().fill(.white).frame(width: 2, height: 11) }
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged { value in
                let t = (value.location.x - 7) / width * seconds
                player.pause()
                let gap = min(seconds, 0.12)
                if first { start = max(0, min(end-gap, t)) }
                else { end = min(seconds, max(start+gap, t)) }
                player.currentItem?.forwardPlaybackEndTime = range.end
                player.currentItem?.reversePlaybackEndTime = range.start
                player.seek(to: first ? range.start : range.end, toleranceBefore: .zero, toleranceAfter: .zero)
            }.onEnded { _ in
                player.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            })
            .accessibilityLabel(first ? "起点" : "终点")
    }

    @MainActor private func export(copy: Bool) {
        guard !working else { return }
        player.pause()
        let type: UTType = gif ? .gif : .mpeg4Movie
        let name = SnipSession.filename("录屏") + (gif ? ".gif" : ".mp4")
        var destination: URL?
        if !copy {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [type]
            panel.nameFieldStringValue = name
            guard panel.runModal() == .OK, let result = panel.url else { return }
            destination = result
        }
        fraction = 0
        working = true
        lock(true)
        error = ""
        let input = url, interval = range, isGIF = gif
        let output = url.deletingLastPathComponent().appendingPathComponent(name)
        Task {
            defer { working = false; lock(false) }
            do {
                try await Task.detached(priority: .userInitiated) {
                    if isGIF {
                        try SnipExport.gif(input, range: interval, to: output) { value in
                            Task { @MainActor in fraction = value }
                        }
                    }
                    else { try await SnipExport.movie(input, range: interval, to: output) }
                }.value
                if let destination {
                    try Data(contentsOf: output, options: .mappedIfSafe).write(to: destination, options: .atomic)
                } else {
                    // File URL consumers may paste after the review window closes.
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Neven-copy-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    let file = directory.appendingPathComponent(name)
                    try FileManager.default.moveItem(at: output, to: file)
                    let item = NSPasteboardItem()
                    item.setString(file.absoluteString, forType: .fileURL)
                    if isGIF { item.setData(try Data(contentsOf: file), forType: .init(UTType.gif.identifier)) }
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.writeObjects([item]) else { throw SnipError("无法复制，请尝试保存文件。") }
                }
                done()
            } catch {
                try? FileManager.default.removeItem(at: output)
                self.error = error.localizedDescription
            }
        }
    }
}
