import AppKit
import AVFoundation
import OSLog
import ScreenCaptureKit
import SwiftUI

@MainActor
final class SnipController: ObservableObject {
    static let shared = SnipController()
    var storeScreenshot: ((SnipDestination, Data) throws -> Void)?
    @Published private(set) var available = false
    @Published private(set) var binding = NativeShortcut.snipDefault
    private var shortcut: GlobalShortcut?
    private var preparation: Task<Void, Never>?
    private var maintenance: Task<Void, Never>?
    @Published private(set) var session: SnipSession?
    var menuTitle: String { available ? "截图与录屏  \(binding.label)" : "截图与录屏…" }

    func start() {
        if shortcut == nil { _ = register(NativeShortcutAction.snip.saved) }
    }

    func prepareRecognition() {
        guard preparation == nil, maintenance == nil else { return }
        preparation = Task(priority: .utility) { [weak self] in
            // Let the first window render. If the shortcut was used right at
            // launch, the actual crop gets the first turn instead of a probe.
            do {
                repeat { try await Task.sleep(for: .milliseconds(750)) }
                while self?.session != nil
            } catch { return }
            let start = ContinuousClock.now
            let needsRefresh = await SnipTextReader.shared.prepare()
            guard !Task.isCancelled, let self else { return }
            preparation = nil
            let elapsed = start.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            Logger(subsystem: "com.neven.suishouinbox", category: "SnipOCR")
                .notice("OCR preparation finished in \(ms, privacy: .public) ms")
            guard needsRefresh else { return }
            maintenance = Task(priority: .utility) { [weak self] in
                while self != nil, !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(25), tolerance: .seconds(2)) }
                    catch { return }
                    let system = ProcessInfo.processInfo
                    guard self?.session == nil, !system.isLowPowerModeEnabled,
                          system.thermalState == .nominal || system.thermalState == .fair else { continue }
                    // Do not repeatedly cold-start a failed or evicted model.
                    let began = ContinuousClock.now
                    do { try await SnipTextReader.shared.refreshIfIdle() }
                    catch { return }
                    if began.duration(to: .now) >= .seconds(2) { return }
                }
            }
        }
    }

    func suspendRecognitionPreparation() {
        preparation?.cancel()
        preparation = nil
        maintenance?.cancel()
        maintenance = nil
    }

    func register(_ value: NativeShortcut) -> Bool {
        if available && value == binding { return true }
        let next = GlobalShortcut(keyCode: value.keyCode, modifiers: value.modifiers, identifier: 4) {
            [weak self] in self?.begin()
        }
        guard next.isRegistered else { return false }
        shortcut?.unregister()
        shortcut = next
        binding = value
        available = true
        return true
    }

    func begin() {
        if let session { session.bringForward(); return }
        let current = SnipSession { [weak self] in self?.session = nil }
        session = current
        Task { await current.begin() }
    }
}

@MainActor
final class SnipPanel: NSPanel {
    weak var controls: SnipSession?
    weak var textOverlay: NSPanel?
    private weak var hintSource: SnipHint.Anchor?
    private var pendingHint: Task<Void, Never>?
    private var bubble: SnipHint.Bubble?

    func dismissHint(from source: SnipHint.Anchor? = nil) {
        guard source == nil || source === hintSource else { return }
        pendingHint?.cancel()
        pendingHint = nil
        hintSource = nil
        bubble?.removeFromSuperview()
        bubble = nil
    }

    func scheduleHint(from source: SnipHint.Anchor) {
        dismissHint()
        hintSource = source
        pendingHint = Task { [weak self, weak source] in
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            guard let self, let source, source === self.hintSource, source.window === self,
                  !source.isHiddenOrHasHiddenAncestor, self.isVisible,
                  source.bounds.contains(source.convert(self.mouseLocationOutsideOfEventStream, from: nil)) else { return }
            self.showHint(from: source)
        }
    }

    func showHint(from source: SnipHint.Anchor) {
        guard let root = contentView else { return }
        let target = root.convert(source.bounds, from: source)
        let label = NSTextField(labelWithString: source.text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        label.setFrameOrigin(CGPoint(x: 8, y: 5))
        let size = CGSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let safe = root.bounds.insetBy(dx: 5, dy: 5)
        let below = target.maxY + 18
        let y = below + size.height <= safe.maxY ? below : target.minY - size.height - 18
        let tip = SnipHint.Bubble(frame: CGRect(x: target.midX - size.width / 2, y: y,
                                                width: size.width, height: size.height).integral.snipClamped(to: safe))
        tip.wantsLayer = true
        tip.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.95).cgColor
        tip.layer?.cornerRadius = 7
        tip.layer?.borderWidth = 0.5
        tip.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        tip.addSubview(label)
        root.addSubview(tip, positioned: .above, relativeTo: nil)
        bubble = tip
    }

    override func orderOut(_ sender: Any?) {
        dismissHint()
        super.orderOut(sender)
    }

    override func sendEvent(_ event: NSEvent) {
        if let textOverlay, textOverlay.isVisible {
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                textOverlay.performClose(nil)
            }
            return
        }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel: dismissHint()
        default: break
        }
        if event.type == .keyDown, let controls,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if event.isARepeat { return }
            switch event.keyCode {
            case 36, 76: controls.finishLive(); return
            case 49 where controls.mode == .record: controls.pause(); return
            case 53: controls.cancel(); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    init(frame: CGRect, interactive: Bool = true) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        hidesOnDeactivate = false
        ignoresMouseEvents = !interactive
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        level = .screenSaver
        acceptsMouseMovedEvents = true
        setFrame(frame, display: true)
    }
}

@MainActor
final class SnipSession: ObservableObject {
    private struct Surface {
        let screen: NSScreen
        let display: SCDisplay
        let panel: SnipPanel
        let canvas: SnipCanvas
        let top: NSView
    }

    @Published private(set) var mode = SnipMode.still
    @Published var tool: SnipTool?
    @Published var options = SnipMovieOptions()
    @Published var busy = false
    @Published private(set) var recognizing = false
    @Published var progress = ""
    @Published var preview: CGImage?
    @Published var scrollHeight = 0
    @Published var started = Date()
    @Published var pausedAt: Date?
    @Published var pauseDuration: TimeInterval = 0
    var paused: Bool { pausedAt != nil }
    private(set) weak var canvas: SnipCanvas?
    private var current: Surface? { surfaces.first { $0.canvas === canvas } }
    private var surfaces = [Surface]()
    private var toolbar: NSView?
    private var toolsOrigin: CGPoint?
    private var runner: Task<Void, Never>?
    private let pickerID = UUID()
    private var preparingFallback: Task<Void, Never>?
    private(set) var selectionRead: Task<String, Error>?
    private var partialText: SnipTextPanel.Document?
    @Published private(set) var hud: SnipPanel?
    private var outline: SnipPanel?
    private var previewPanel: NSPanel?
    private var stitch: SnipStitch?
    private var scrollingSource: SnipSource?
    private var recorder: SnipRecorder?
    private var folder: URL?
    private var monitor: Any?
    private var finished = false
    @Published private(set) var stopping = false
    private var longWindow: SnipPanel?
    private let onEnd: () -> Void

    init(onEnd: @escaping () -> Void) { self.onEnd = onEnd }

    func begin() async {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            let alert = NSAlert()
            alert.messageText = "请允许 Dot清单 截取屏幕"
            alert.informativeText = "在「隐私与安全性 → 录屏与系统录音」中打开「Dot清单」或「Neven」。如果已经打开，请退出并重新打开 Dot清单，再试一次。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn,
               let link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(link)
            }
            close()
            return
        }
        let system = ProcessInfo.processInfo
        if !system.isLowPowerModeEnabled && (system.thermalState == .nominal || system.thermalState == .fair) {
            preparingFallback = Task(priority: .utility) { [pickerID] in
                await SnipTextReader.shared.prepareForPicker(pickerID)
            }
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let screens = NSScreen.screens
            let height = screens.first?.frame.height ?? 0
            let sources = screens.compactMap { screen -> (NSScreen, SnipSource)? in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                      let display = content.displays.first(where: { $0.displayID == id.uint32Value }) else { return nil }
                return (screen, SnipSource(display: display, area: CGRect(origin: .zero, size: screen.frame.size),
                                           scale: screen.backingScaleFactor))
            }
            guard !sources.isEmpty else { throw SnipError("没有找到可以截取的显示器。") }
            let frames = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
                for (i, pair) in sources.enumerated() {
                    let source = pair.1
                    group.addTask { (i, try await source.image()) }
                }
                var images = [Int: CGImage]()
                for try await (i, image) in group { images[i] = image }
                return images
            }
            guard !finished else { return }
            for (i, pair) in sources.enumerated() {
                let (screen, source) = pair
                guard let image = frames[i] else { continue }
                let area = CGRect(x: screen.frame.minX, y: height-screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
                let windows = content.windows.compactMap { w -> CGRect? in
                    let r = w.frame.intersection(area)
                    guard w.windowLayer == 0, w.isOnScreen, r.width >= 40, r.height >= 30 else { return nil }
                    return r.offsetBy(dx: -area.minX, dy: -area.minY)
                }
                let view = SnipCanvas(photo: image, size: screen.frame.size, windows: windows)
                view.session = self
                let panel = SnipPanel(frame: screen.frame)
                panel.contentView = view
                let top = NSHostingView(rootView: SnipModesBar(session: self))
                let size = top.fittingSize
                top.frame = CGRect(x: (screen.frame.width-size.width)/2, y: max(6, screen.safeAreaInsets.top + 4),
                                   width: size.width, height: size.height)
                view.addSubview(top)
                surfaces.append(Surface(screen: screen, display: source.display, panel: panel, canvas: view, top: top))
                panel.orderFrontRegardless()
            }
            if let first = surfaces.first(where: { $0.screen.frame.contains(NSEvent.mouseLocation) }) ?? surfaces.first {
                focus(first.canvas)
                refocus()
            } else { throw SnipError("截图没有成功，请重试。") }
            monitor = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.previewPanel == nil else { return }
                    if self.recorder != nil { self.stopRecording(discard: false) }
                    else if self.stitch != nil { self.finishScroll() }
                    else { self.close() }
                }
            }
        } catch { close(); Self.alert(error.localizedDescription) }
    }

    func refocus() {
        guard let canvas else { return }
        canvas.window?.makeKeyAndOrderFront(nil)
        canvas.window?.makeFirstResponder(canvas)
    }

    func bringForward() {
        if let previewPanel { previewPanel.makeKeyAndOrderFront(nil) }
        else if let hud { hud.makeKeyAndOrderFront(nil) }
        else if !busy { refocus() }
    }

    func focus(_ view: SnipCanvas) {
        guard canvas !== view else { return }
        invalidateSelectionText()
        toolsOrigin = nil
        canvas?.reset()
        toolbar?.removeFromSuperview()
        toolbar = nil
        canvas = view
    }

    func change(_ value: SnipMode) {
        guard !busy else { return }
        if value != mode { invalidateSelectionText() }
        canvas?.commitText()
        mode = value
        tool = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        canvas?.needsDisplay = true
        positionTools()
        refocus()
        prepareSelectionText()
    }

    func rememberToolsPosition(_ origin: CGPoint) { toolsOrigin = origin }

    func positionTools(dragging: Bool = false) {
        guard let canvas, !canvas.isLong else { return }
        if canvas.selection == nil { toolsOrigin = nil }
        guard !dragging, let rect = canvas.selection else {
            toolbar?.isHidden = true
            return
        }
        let bar = toolbar ?? NSHostingView(rootView: SnipToolsBar(session: self))
        if toolbar == nil { canvas.addSubview(bar); toolbar = bar }
        bar.isHidden = false
        let size = bar.fittingSize
        let safe = canvas.bounds.insetBy(dx: 4, dy: 4)
        if let toolsOrigin {
            bar.frame = CGRect(origin: toolsOrigin, size: size).snipClamped(to: safe)
            return
        }
        var y = rect.maxY + 2
        if y + size.height > safe.maxY {
            y = rect.minY - size.height > 60 ? rect.minY-size.height : safe.maxY-size.height
        }
        bar.frame = CGRect(x: rect.maxX - size.width + 9, y: y, width: size.width, height: size.height).snipClamped(to: safe)
        if let top = current?.top, top.frame.intersects(bar.frame) {
            bar.frame.origin.y = min(safe.maxY - bar.frame.height, top.frame.maxY + 4)
        }
    }

    func finishLive() {
        guard !stopping, hud != nil else { return }
        if mode == .scroll { finishScroll() }
        else if !busy { stopRecording(discard: false) }
    }

    func confirm() {
        switch mode {
        case .still: copy()
        case .scroll: startScroll(automatic: false)
        case .record: record()
        }
    }

    func fileScreenshot(_ destination: SnipDestination) {
        guard !finished, !busy, mode == .still, let canvas, canvas.selection != nil else { return }
        do {
            let image = try canvas.output()
            busy = true
            runner = Task {
                defer { busy = false }
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        try SnipImage.png(image)
                    }.value
                    guard !Task.isCancelled, !finished else { return }
                    guard let save = SnipController.shared.storeScreenshot else {
                        throw SnipError("存储尚未就绪，请重试。")
                    }
                    try save(destination, data)
                    close()
                } catch {
                    if !finished { showError(error.localizedDescription) }
                }
            }
        } catch { showError(error.localizedDescription) }
    }

    func copy() {
        guard !busy, let canvas, mode == .still, canvas.selection != nil else { return }
        do {
            let image = try canvas.output()
            hidePickers()
            // Put the image on the pasteboard immediately. Let AppKit supply the
            // requested representation only when a paste target asks for it.
            let board = NSPasteboard.general
            board.clearContents()
            guard board.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
            else { throw SnipError("无法复制到剪贴板。") }
            close()
        } catch { showError(error.localizedDescription) }
    }

    private func hidePickers() {
        surfaces.forEach { $0.panel.orderOut(nil) }
        longWindow?.orderOut(nil)
    }

    private func restorePickers() {
        if longWindow == nil { surfaces.forEach { $0.panel.orderFrontRegardless() } }
        refocus()
    }

    func save() {
        guard !busy, let canvas, mode == .still, canvas.selection != nil else { return }
        do {
            let image = try canvas.output()
            hidePickers()
            let save = NSSavePanel()
            save.allowedContentTypes = [.png]
            save.nameFieldStringValue = Self.filename("截图") + ".png"
            NSApp.activate(ignoringOtherApps: true)
            guard save.runModal() == .OK, let url = save.url else { restorePickers(); return }
            busy = true
            runner = Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try SnipImage.png(image).write(to: url, options: .atomic)
                    }.value
                    close()
                } catch { busy = false; showError(error.localizedDescription) }
            }
        } catch { showError(error.localizedDescription) }
    }

    static func filename(_ name: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return name + " " + fmt.string(from: Date())
    }

    func pin() {
        guard let canvas else { return }
        do {
            let image = try canvas.output()
            let screen = canvas.window?.screen ?? NSScreen.main
            let rect = canvas.window?.convertToScreen(canvas.convert(canvas.selection ?? canvas.bounds, to: nil))
            close()
            if let screen { SnipPin.show(image, rect: rect ?? screen.visibleFrame, screen: screen) }
        } catch { showError(error.localizedDescription) }
    }

    func invalidateSelectionText() {
        selectionRead?.cancel()
        selectionRead = nil
    }

    func prepareSelectionText() {
        let system = ProcessInfo.processInfo
        guard !finished, !busy, mode == .still, selectionRead == nil,
              !system.isLowPowerModeEnabled, system.thermalState == .nominal || system.thermalState == .fair,
              let crop = canvas?.recognitionCrop() else { return }
        // A quick copy, tab change or repeated arrow press should cost no OCR.
        selectionRead = Task(priority: .utility) { [weak self] in
            try await Task.sleep(for: .milliseconds(25))
            do {
                return try await SnipTextReader.shared.recognize(crop)
            } catch {
                // Background failures must be silent and must not poison the
                // next explicit attempt or replace a more recent selection.
                if !Task.isCancelled { self?.selectionRead = nil }
                throw error
            }
        }
    }

    func cancelRecognition() {
        guard recognizing else { return }
        // Dismiss immediately. Let the active Vision call finish before the
        // reader accepts new work, even when the user retries right away.
        runner?.cancel()
        runner = nil
        invalidateSelectionText()
        partialText = nil
        recognizing = false
        busy = false
    }

    func ocr() {
        guard let canvas, !busy, mode == .still, !finished else { return }
        do {
            canvas.commitText()
            let cached = selectionRead
            let image = cached == nil ? try canvas.output() : nil
            busy = true
            recognizing = true
            runner = Task(priority: .userInitiated) { [weak self] in
                do {
                    try Task.checkCancellation()
                    let text: String
                    if let cached {
                        text = try await cached.value
                    } else if let image {
                        let preview = SnipTextPanel.Document()
                        self?.partialText = preview
                        text = try await SnipTextReader.shared.recognize(image) { [weak self, weak preview] first in
                            Task { @MainActor in
                                guard let self, let preview, self.partialText === preview, self.recognizing else { return }
                                preview.text = first
                                self.presentText(preview)
                            }
                        }
                    } else { return }
                    guard let self, !Task.isCancelled, !finished else { return }
                    runner = nil
                    recognizing = false
                    busy = false
                    let document = partialText ?? SnipTextPanel.Document()
                    partialText = nil
                    document.text = text
                    document.complete = true
                    if previewPanel == nil { presentText(document) }
                } catch {
                    guard let self, !Task.isCancelled, !finished else { return }
                    cancelRecognition()
                    previewPanel?.orderOut(nil)
                    restoreTextTools()
                    previewPanel = nil
                    showError(error.localizedDescription)
                }
            }
        } catch { showError(error.localizedDescription) }
    }

    private func presentText(_ document: SnipTextPanel.Document) {
        guard let canvas, let window = canvas.window, let screen = window.screen ?? NSScreen.main else { return }
        let area = (canvas.selection ?? canvas.bounds).intersection(canvas.visibleRect)
        let anchor = window.convertToScreen(canvas.convert(area, to: nil))
        toolbar?.isHidden = true
        surfaces.forEach { $0.top.isHidden = true; $0.panel.dismissHint() }
        previewPanel = SnipTextPanel.show(document, anchor: anchor, screen: screen, back: { [weak self] in
            self?.cancelRecognition()
            self?.restoreTextTools()
            self?.previewPanel = nil
            self?.restorePickers()
        }, done: { [weak self] in self?.close() })
        surfaces.forEach { $0.panel.textOverlay = previewPanel }
        longWindow?.textOverlay = previewPanel
    }

    private func restoreTextTools() {
        toolbar?.isHidden = false
        surfaces.forEach { $0.top.isHidden = false; $0.panel.textOverlay = nil }
        longWindow?.textOverlay = nil
    }

    static func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "截图与录屏"
        alert.informativeText = message
        alert.addButton(withTitle: "知道了")
        alert.window.level = .screenSaver
        alert.runModal()
    }

    private func showError(_ message: String) {
        hidePickers()
        Self.alert(message)
        if !finished { restorePickers() }
    }

    func cancel() {
        guard !stopping else { return }
        if recorder != nil {
            guard !busy else { return }
            let resume = !paused
            if resume { pause() }
            let alert = NSAlert()
            alert.messageText = "放弃这次录屏？"
            alert.informativeText = "放弃后不会保留录制内容。"
            alert.addButton(withTitle: "继续录制")
            alert.addButton(withTitle: "放弃录制")
            alert.window.level = .screenSaver
            if alert.runModal() == .alertSecondButtonReturn { stopRecording(discard: true) }
            else if resume { pause() }
        } else { close() }
    }

    private func clearHUD() {
        hud?.orderOut(nil)
        hud?.contentView = nil
        hud = nil
        outline?.orderOut(nil)
        outline = nil
    }

    private func close() {
        guard !finished else { return }
        finished = true
        preparingFallback?.cancel()
        Task { [pickerID] in await SnipTextReader.shared.endPicker(pickerID) }
        invalidateSelectionText()
        cancelRecognition()
        runner?.cancel()
        runner = nil
        if let monitor { NotificationCenter.default.removeObserver(monitor) }
        monitor = nil
        clearHUD()
        hidePickers()
        surfaces.forEach { $0.panel.contentView = nil; $0.top.removeFromSuperview() }
        surfaces.removeAll()
        toolbar?.removeFromSuperview()
        toolbar = nil
        longWindow?.contentView = nil
        longWindow = nil
        previewPanel?.orderOut(nil)
        previewPanel?.contentView = nil
        previewPanel = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        NSCursor.arrow.set()
        onEnd()
    }

    static func controlFrame(size: CGSize, selection: CGRect, in screen: CGRect) -> CGRect {
        let candidates = [
            CGPoint(x: selection.maxX - size.width, y: selection.minY - size.height),
            CGPoint(x: selection.maxX - size.width, y: selection.maxY),
            CGPoint(x: selection.maxX, y: selection.maxY - size.height),
            CGPoint(x: selection.minX - size.width, y: selection.maxY - size.height)
        ].map { CGRect(origin: $0, size: size).snipClamped(to: screen) }
        return candidates.first(where: { $0.intersection(selection).isEmpty }) ?? candidates[0]
    }

    private func liveSource(_ surface: Surface, rect: CGRect) async throws -> SnipSource {
        let area = surface.screen.frame
        let selection = CGRect(x: area.minX + rect.minX, y: area.maxY - rect.maxY,
                               width: rect.width, height: rect.height)
        hidePickers()
        NSCursor.arrow.set()
        let border = SnipPanel(frame: selection.insetBy(dx: -2, dy: -2), interactive: false)
        border.contentView?.wantsLayer = true
        border.contentView?.layer?.borderColor = NSColor.systemBlue.cgColor
        border.contentView?.layer?.borderWidth = 2
        border.orderFrontRegardless()
        outline = border

        let size = mode == .record ? CGSize(width: 288, height: 68) : CGSize(width: 374, height: 110)
        let frame = Self.controlFrame(size: size, selection: selection, in: surface.screen.visibleFrame)
        let bar = SnipPanel(frame: frame)
        bar.isMovableByWindowBackground = true
        bar.contentView = NSHostingView(rootView: SnipRunningBar(session: self).frame(width: size.width, height: size.height))
        bar.title = mode == .scroll ? "滚动截图控制条" : "录屏控制条"
        bar.controls = self
        hud = bar
        bar.makeKeyAndOrderFront(nil)
        // The filter below excludes the HUD and border. No fixed-delay screen reads.
        await Task.yield()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        let ids = [bar, border].map { CGWindowID($0.windowNumber) }
        let hidden = content.windows.filter { ids.contains($0.windowID) }
        let filter: SCContentFilter
        if hidden.contains(where: { $0.windowID == ids[0] }) {
            filter = SCContentFilter(display: surface.display, excludingWindows: hidden)
        } else if let app = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
            // Some systems omit non-activating panels from the shareable windows.
            // Keep existing application windows visible, but never capture our HUD.
            let visible = content.windows.filter {
                $0.owningApplication?.processID == app.processID && $0.isOnScreen &&
                $0.windowLayer == 0 && !ids.contains($0.windowID)
            }
            filter = SCContentFilter(display: surface.display, excludingApplications: [app], exceptingWindows: visible)
        } else {
            throw SnipError("无法从画面中排除控制条，请重新框选。")
        }
        return SnipSource(display: surface.display, area: rect, scale: surface.screen.backingScaleFactor, filter: filter)
    }

    func startScroll(automatic: Bool) {
        guard !busy, let surface = current, let rect = canvas?.selection else { return }
        guard rect.width >= 70, rect.height >= 100 else { showError("请框选更大的滚动区域。"); return }
        if automatic && !CGPreflightPostEventAccess() {
            hidePickers()
            let allowed = CGRequestPostEventAccess()
            restorePickers()
            if !allowed { showError("自动滚动需要辅助功能权限。也可以直接选择手动滚动。"); return }
        }
        busy = true
        progress = "准备中…"
        runner = Task { [self] in
            do {
                let source = try await liveSource(surface, rect: rect)
                let first = try await source.image()
                try Task.checkCancellation()
                let collector = try SnipStitch(first: first)
                scrollingSource = source
                stitch = collector
                preview = try collector.render(maxWidth: 100)
                scrollHeight = collector.height
                progress = automatic ? "正在向下滚动" : "在选区里向下滚动"
                var misses = 0, still = 0, auto = automatic
                let location = CGPoint(x: surface.display.frame.origin.x + rect.midX, y: surface.display.frame.origin.y + rect.midY)
                let clock = ContinuousClock()
                var nextSample = clock.now
                while !Task.isCancelled {
                    if auto {
                        let delta = Int32(min(155, rect.height * 0.23))
                        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                            wheel1: -delta, wheel2: 0, wheel3: 0)
                        event?.location = location
                        event?.post(tap: .cghidEventTap)
                    }
                    if auto {
                        try await Task.sleep(for: .milliseconds(280))
                    } else {
                        // Make capture and matching part of the frame budget. Back off
                        // only while the underlying scroll view is idle.
                        try await clock.sleep(until: nextSample)
                        nextSample = clock.now.advanced(by: .milliseconds(still > 9 ? 180 : 90))
                    }
                    let image = try await source.image()
                    try Task.checkCancellation()
                    let result = try await Task.detached(priority: .userInitiated) { try collector.append(image) }.value
                    try Task.checkCancellation()
                    switch result {
                    case .added:
                        misses = 0
                        still = 0
                        preview = try collector.render(maxWidth: 100)
                        scrollHeight = collector.height
                        progress = auto ? "正在向下滚动" : "继续滚动或点完成"
                    case .stationary:
                        still += 1
                        if auto && still >= 4 {
                            auto = false
                            progress = "已停止滚动"
                        }
                    case .noMatch:
                        misses += 1
                        auto = false
                        if misses >= 2 { progress = "未接上，向上回滚一点或完成" }
                    case .limit:
                        progress = "已达长图上限"
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled, !finished else { return }
                if stitch != nil { progress = "采集中断，可保留已拼接部分" }
                else { clearHUD(); busy = false; showError(error.localizedDescription) }
            }
        }
    }

    func finishScroll() {
        guard let stitch, let screen = current?.screen, !stopping else { return }
        stopping = true
        let previous = runner
        previous?.cancel()
        progress = "正在生成长图…"
        runner = Task { [self] in
            // Wait for any in-flight match before reading the assembled strips.
            await previous?.value
            guard !finished else { return }
            do {
                // A click immediately after scrolling can otherwise lose the last segment.
                let tail = try? await scrollingSource?.image()
                scrollingSource = nil
                let image = try await Task.detached(priority: .userInitiated) {
                    if let tail { _ = try? stitch.append(tail) }
                    return try stitch.render()
                }.value
                guard !finished else { return }
                clearHUD()
                self.stitch = nil
                self.preview = nil
                busy = false
                stopping = false
                mode = .still
                tool = nil
                editLong(image, on: screen)
            } catch { close(); Self.alert(error.localizedDescription) }
        }
    }

    private func editLong(_ image: CGImage, on screen: NSScreen) {
        let panel = SnipPanel(frame: screen.frame)
        panel.backgroundColor = NSColor.windowBackgroundColor
        let body = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 70, width: body.bounds.width,
                                                height: body.bounds.height - 76 - screen.safeAreaInsets.top))
        let width = min(CGFloat(image.width)/screen.backingScaleFactor, scroll.frame.width-30)
        let view = SnipCanvas(photo: image, size: CGSize(width: width, height: width * CGFloat(image.height) / CGFloat(image.width)), windows: [])
        view.isLong = true
        view.session = self
        view.selection = view.bounds
        let container = NSView(frame: NSRect(x: 0, y: 0, width: scroll.frame.width, height: max(view.frame.height, scroll.frame.height)))
        container.addSubview(view)
        view.setFrameOrigin(NSPoint(x: (container.frame.width - width)/2, y: container.frame.height - view.frame.height))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = container
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0,container.frame.height - scroll.frame.height)))
        body.addSubview(scroll)
        toolbar?.removeFromSuperview()
        let bar = NSHostingView(rootView: SnipToolsBar(session: self))
        bar.frame = CGRect(origin: CGPoint(x: (body.frame.width - bar.fittingSize.width)/2, y: 4), size: bar.fittingSize)
        body.addSubview(bar)
        toolbar = bar
        canvas = view
        panel.contentView = body
        longWindow = panel
        refocus()
    }

    func record() {
        guard !busy, let surface = current, let rect = canvas?.selection else { return }
        guard rect.width >= 16, rect.height >= 16 else { showError("录屏区域过小。"); return }
        busy = true
        runner = Task { [self] in
            do {
                if options.capturesMic {
                    hidePickers()
                    let access = await AVCaptureDevice.requestAccess(for: .audio)
                    try Task.checkCancellation()
                    guard access else { throw SnipError("未获得麦克风权限。请关闭麦克风，或在系统设置中允许 Dot清单 使用麦克风。") }
                }
                let source = try await liveSource(surface, rect: rect)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Neven-record-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                         attributes: [.posixPermissions: 0o700])
                self.folder = folder
                let writer = try SnipRecorder(source: source, options: options, url: folder.appendingPathComponent("source.mp4")) {
                    [weak self] reason in self?.stopRecording(discard: false, interruption: reason)
                }
                recorder = writer
                try await writer.start()
                started = Date()
                busy = false
            } catch {
                guard !finished else { return }
                recorder = nil
                if let folder { try? FileManager.default.removeItem(at: folder); self.folder = nil }
                clearHUD()
                busy = false
                showError(error.localizedDescription)
            }
        }
    }

    func pause() {
        guard !busy, let recorder else { return }
        if let date = pausedAt {
            pauseDuration += Date().timeIntervalSince(date)
            pausedAt = nil
        } else { pausedAt = Date() }
        recorder.setPaused(paused)
    }

    func stopRecording(discard: Bool, interruption: String? = nil) {
        guard let writer = recorder, !stopping else { return }
        stopping = true
        busy = true
        let previous = runner
        runner = Task { [self] in
            await previous?.value
            guard recorder != nil else { stopping = false; return }
            do {
                try await writer.finish(discard: discard)
                clearHUD()
                recorder = nil
                if discard { close(); return }
                let movie = AVURLAsset(url: writer.url)
                let duration = try await movie.load(.duration).seconds
                guard duration.isFinite && duration > 0 else { throw SnipError("录制时间太短，请重试。") }
                if let interruption { Self.alert("录屏中断，已保留录到的部分。\n" + interruption) }
                previewPanel = SnipReview.show(url: writer.url, seconds: duration, gif: options.gif) { [weak self] in self?.close() }
            } catch { close(); Self.alert(interruption ?? error.localizedDescription) }
        }
    }
}
