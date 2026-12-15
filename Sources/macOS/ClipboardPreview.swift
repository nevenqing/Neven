import AppKit
import Darwin
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

@MainActor
enum ClipboardPreview {
    private static let fileThumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func previewFiles(_ urls: [URL]) -> (files: [URL], temporaryDirectory: URL?) {
        var directory: URL?
        var copyBudget = 24 * 1024 * 1024
        var files: [URL] = []
        for (index, original) in urls.enumerated() {
            guard let file = localFile(original) else { continue }
            let candidate = file.url
            var preview = candidate
            let bytes = Int(file.revision.st_size)
            if bytes > 0, bytes <= copyBudget, !Self.hasImageExtension(candidate),
               let source = CGImageSourceCreateWithURL(candidate as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let type = CGImageSourceGetType(source), let imageExtension = imageFileExtension(type as String) {
                do {
                    if directory == nil { directory = try makeTemporaryDirectory() }
                    if let directory {
                        let folder = directory.appendingPathComponent(String(index), isDirectory: true)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                        let typedFile = folder.appendingPathComponent(original.deletingPathExtension().lastPathComponent)
                            .appendingPathExtension(imageExtension)
                        try FileManager.default.copyItem(at: candidate, to: typedFile)
                        copyBudget -= bytes
                        preview = typedFile
                    }
                } catch {
                    // The original local path is still available to Quick Look if staging fails.
                }
            }
            files.append(preview)
        }
        return (files, directory)
    }

    private static func localFile(_ url: URL) -> (url: URL, revision: stat)? {
        guard url.isFileURL, url.host.map({ $0.isEmpty || $0 == "localhost" }) != false else { return nil }
        let file = url.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.volumeIsLocalKey, .isPackageKey]),
              values.volumeIsLocal == true else { return nil }
        var revision = stat()
        guard file.withUnsafeFileSystemRepresentation({ path in path.map { Darwin.lstat($0, &revision) } ?? -1 }) == 0,
              revision.st_flags & UInt32(SF_DATALESS) == 0,
              revision.st_mode & S_IFMT == S_IFREG || values.isPackage == true else { return nil }
        return (file, revision)
    }

    static func fileThumbnail(_ urls: [URL], maxPixels: Int) async -> (url: URL, image: NSImage)? {
        let generator = QLThumbnailGenerator.shared
        let size = CGSize(width: maxPixels, height: maxPixels)
        for url in urls.prefix(4) {
            guard !Task.isCancelled else { return nil }
            guard let file = localFile(url) else { continue }
            let date = file.revision.st_mtimespec
            let key = "\(file.url.path):\(file.revision.st_ino):\(date.tv_sec):\(date.tv_nsec):\(file.revision.st_size):\(maxPixels)" as NSString
            if let image = fileThumbnails.object(forKey: key) { return (url, image) }

            let type = UTType(filenameExtension: file.url.pathExtension)
            let tryImageFirst = hasImageExtension(file.url) || type?.isDynamic != false
            var bitmap: CGImage?
            if tryImageFirst { bitmap = await fileImageThumbnail(file.url, maxPixels: maxPixels) }
            if bitmap == nil, !Task.isCancelled {
                let request = QLThumbnailGenerator.Request(fileAt: file.url, size: size, scale: 1,
                                                           representationTypes: [.thumbnail, .lowQualityThumbnail])
                let thumbnail = try? await withTaskCancellationHandler {
                    try await generator.generateBestRepresentation(for: request)
                } onCancel: {
                    generator.cancel(request)
                }
                bitmap = thumbnail?.cgImage
            }
            if bitmap == nil, !tryImageFirst, !Task.isCancelled {
                bitmap = await fileImageThumbnail(file.url, maxPixels: maxPixels)
            }
            guard !Task.isCancelled else { return nil }
            guard let bitmap else { continue }
            let image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
            fileThumbnails.setObject(image, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
            return (url, image)
        }
        return nil
    }

    static func imageThumbnail(_ data: Data, maxPixels: Int) async -> NSImage? {
        guard let bitmap = await createImageThumbnail(maxPixels: maxPixels, makeSource: {
            CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        }) else { return nil }
        return NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
    }

    fileprivate static func fileImageThumbnail(_ file: URL, maxPixels: Int) async -> CGImage? {
        await createImageThumbnail(maxPixels: maxPixels) {
            CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        }
    }

    private static func createImageThumbnail(maxPixels: Int, makeSource: @escaping @Sendable () -> CGImageSource?) async -> CGImage? {
        let task = Task.detached(priority: .utility) { () -> CGImage? in
            guard !Task.isCancelled, let source = makeSource() else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ] as CFDictionary)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return Task.isCancelled ? nil : result
    }

    static func temporaryImageFile(_ data: Data, type: String?) throws -> URL {
        let format = type ?? CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).map { $0 as String }
        guard let fileExtension = format.flatMap(imageFileExtension) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("剪贴板图片").appendingPathExtension(fileExtension)
        do {
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    fileprivate static func hasImageExtension(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "tif", "tiff", "gif", "heic", "heif", "bmp", "webp", "avif"].contains(fileExtension)
            || UTType(filenameExtension: fileExtension)?.conforms(to: .image) == true
    }

    private static func imageFileExtension(_ identifier: String) -> String? {
        switch identifier {
        case "public.png": "png"
        case "public.jpeg": "jpg"
        case "public.tiff": "tiff"
        case "com.compuserve.gif": "gif"
        case "public.heic": "heic"
        case "public.heif": "heif"
        default: UTType(identifier)?.preferredFilenameExtension
        }
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipboard-preview-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}

import Quartz
import SwiftUI

/// Copy the file for this gallery page, never the downsampled display bitmap.
@MainActor
final class AttachmentImageView: NSImageView {
    private let actions: AttachmentImageActions

    init(source: URL, pasteboard: NSPasteboard = .general, actions: AttachmentImageActions? = nil) {
        self.actions = actions ?? AttachmentImageActions(copyImage: {
            if !AttachmentPasteboard.writeImage(at: source, to: pasteboard) { NSSound.beep() }
        })
        super.init(frame: .zero)
        let options = NSMenu()
        for command in self.actions.commands {
            let title = actions == nil ? "复制图片" : command.rawValue
            let item = options.addItem(withTitle: title, action: #selector(performImageAction(_:)), keyEquivalent: "")
            item.representedObject = command.rawValue
            item.target = self
            item.keyEquivalentModifierMask = []
            if actions == nil { item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) }
            if #available(macOS 15, *), command == .file {
                item.keyEquivalentModifierMask = .option
                item.isAlternate = true
            }
        }
        menu = options
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func performImageAction(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String,
              let command = AttachmentImageActions.Command(rawValue: name) else { return }
        actions.perform(command)
    }
}

/// A read-only preview that leaves the invoking app's paste destination intact.
@MainActor
final class OutsideDismissPreview: ObservableObject {
    static let shared = OutsideDismissPreview()

    final class Panel: NSPanel {
        var requestClose: (() -> Void)?
        var imagePage: AttachmentImageView?

        // Catch secondary clicks at the panel, including the margins of a
        // fitted image and the Quick Look fallback's private subviews.
        func imageMenu(for event: NSEvent) -> NSMenu? {
            guard event.type == .rightMouseDown ||
                    (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
                  let contentView,
                  contentView.bounds.contains(contentView.convert(event.locationInWindow, from: nil))
            else { return nil }
            return imagePage?.menu
        }

        override func sendEvent(_ event: NSEvent) {
            if let options = imageMenu(for: event), let contentView {
                NSMenu.popUpContextMenu(options, with: event, for: contentView)
                return
            }
            super.sendEvent(event)
        }

        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func performClose(_ sender: Any?) {
            if let requestClose { requestClose() }
            else { super.performClose(sender) }
        }
    }

    private var panel: Panel?
    private weak var owner: NSWindow?
    private var localEvents: Any?
    private var globalEvents: Any?
    private var ownerClosing: NSObjectProtocol?
    private var closeAction: (() -> Void)?
    private var files: [URL] = []
    private var imageActions: ((Int) -> AttachmentImageActions)?
    @Published private var index = 0
    private var fileContent: NSView?
    private var quickLook: QLPreviewView?
    private var imageLoad: Task<Void, Never>?
    private var readingWebpage = false

    func isPresented(over window: NSWindow?) -> Bool {
        window != nil && owner === window && panel?.isVisible == true
    }

    func show(files: [URL], initialIndex: Int = 0, imageActions: ((Int) -> AttachmentImageActions)? = nil,
              parent: NSWindow? = nil, onDismiss: @escaping () -> Void = {}) {
        guard !files.isEmpty else { onDismiss(); return }
        let parent = parent ?? (NSApp.keyWindow === panel ? owner : NSApp.keyWindow)
        dismiss()
        self.files = files
        self.imageActions = imageActions
        index = files.indices.contains(initialIndex) ? initialIndex : 0
        let view = present(parent: parent, title: files[index].lastPathComponent, onDismiss: onDismiss)
        let content = NSView()
        fileContent = content
        view.contentView = content
        if files.count > 1 {
            let navigation = NSHostingView(rootView: GalleryNavigation(preview: self))
            navigation.sizingOptions = []
            navigation.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            accessory.view = navigation
            view.addTitlebarAccessoryViewController(accessory)
        }
        displayFile()
    }

    func show(text: String, match: String, parent: NSWindow?) {
        dismiss()
        let view = present(parent: parent, title: "剪贴板全文", onDismiss: {})
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.isEditable = false
        editor.isSelectable = true
        editor.textContainerInset = NSSize(width: 18, height: 16)
        editor.font = .systemFont(ofSize: 15)
        editor.string = text
        editor.setAccessibilityLabel("剪贴板全文")
        view.contentView = scroll
        view.makeFirstResponder(editor)
        scroll.layoutSubtreeIfNeeded()
        if !match.isEmpty {
            let range = (text as NSString).localizedStandardRange(of: match)
            if range.location != NSNotFound {
                editor.setSelectedRange(range)
                editor.scrollRangeToVisible(range)
            }
        }

    }

    func show(webpage url: URL, title: String, parent: NSWindow, content: NSView, onDismiss: @escaping () -> Void) {
        guard isPreviewURL(url) else { return }
        dismiss()
        let view = present(parent: parent, title: title, readingWebpage: true, onDismiss: onDismiss)
        let container = NSView()
        view.contentView = container
        content.removeFromSuperview()
        fill(container, with: content, inset: 12)

        let openOriginal = NSHostingView(rootView: CollectionOriginalLink(url: url).padding(.trailing, 8))
        openOriginal.sizingOptions = []
        openOriginal.frame = NSRect(x: 0, y: 0, width: 34, height: 26)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = openOriginal
        view.addTitlebarAccessoryViewController(accessory)
    }

    private func present(parent: NSWindow?, title: String, readingWebpage: Bool = false,
                         onDismiss: @escaping () -> Void) -> Panel {
        let area = (parent?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let frame = Self.previewFrame(in: area, ownerFrame: readingWebpage || parent is NSPanel ? nil : parent?.frame)
        var style: NSWindow.StyleMask = [.titled, .closable, .nonactivatingPanel]
        if readingWebpage { style.insert(.resizable) }
        let view = Panel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        panel = view
        owner = parent
        closeAction = onDismiss
        self.readingWebpage = readingWebpage
        view.title = title
        if readingWebpage { view.minSize = NSSize(width: 360, height: 280) }
        view.requestClose = { [weak self] in self?.dismiss() }
        if let closeButton = view.standardWindowButton(.closeButton) {
            closeButton.target = view
            closeButton.action = #selector(NSWindow.performClose(_:))
        }
        view.standardWindowButton(.miniaturizeButton)?.isHidden = true
        view.standardWindowButton(.zoomButton)?.isHidden = true
        view.isFloatingPanel = true
        view.worksWhenModal = true
        view.isReleasedWhenClosed = false
        view.hasShadow = true
        view.level = .floating
        view.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        view.appearance = parent?.effectiveAppearance
        view.backgroundColor = .windowBackgroundColor
        parent?.addChildWindow(view, ordered: .above)
        view.setFrame(frame, display: false)
        view.orderFrontRegardless()
        view.makeKey()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalEvents = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localEvents = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self.map { $0.handle(event) == nil } ?? false }
            return consumed ? nil : event
        }
        if let parent {
            ownerClosing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
        return view
    }

    static func previewFrame(in screen: NSRect, ownerFrame: NSRect?) -> NSRect {
        let visibleOwner = ownerFrame?.intersection(screen)
        let area = visibleOwner.flatMap { $0.width >= 300 && $0.height >= 240 ? $0 : nil } ?? screen
        let width = min(840, area.width * 0.88)
        let height = min(640, area.height * 0.86)
        return NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let panel else { return event }
        if event.type == .keyDown {
            guard event.window === panel || event.window === owner else { return event }
            switch event.keyCode {
            case 53: dismiss(); return nil
            case 49 where !readingWebpage && (!files.indices.contains(index) || AttachmentFileKind(files[index]) != .video):
                dismiss(); return nil
            case 123 where index > 0: stepFile(-1); return nil
            case 124 where index + 1 < files.count: stepFile(1); return nil
            default: return event
            }
        }
        var target = event.window
        while let window = target {
            if window === panel { return event }
            target = window.parent
        }
        if let point = event.window?.convertPoint(toScreen: event.locationInWindow), panel.frame.contains(point) {
            return event
        }
        let clickOnOwner = owner != nil && event.window === owner
        dismiss()
        return clickOnOwner ? nil : event
    }

    private func stepFile(_ offset: Int) {
        let next = index + offset
        guard files.indices.contains(next) else { return }
        index = next
        displayFile()
    }

    private func displayFile() {
        guard let panel, let fileContent else { return }
        let file = files[index]
        panel.title = file.lastPathComponent
        panel.imagePage = nil
        imageLoad?.cancel()
        for subview in fileContent.subviews where subview !== quickLook { subview.removeFromSuperview() }
        if AttachmentFileKind(file) == .video {
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            let movie = AttachmentVideoPlayer(url: file) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
            let host = NSHostingView(rootView: movie)
            host.sizingOptions = []
            fill(fileContent, with: host, inset: 16)
        } else if ClipboardPreview.hasImageExtension(file) {
            quickLook?.isHidden = true
            var actions = imageActions?(index)
            if let remove = actions?.remove {
                actions?.remove = { [weak self, weak panel, page = index] in
                    guard let self, let panel, self.panel === panel, self.index == page else { return }
                    self.dismiss()
                    remove()
                }
            }
            let imageView = AttachmentImageView(source: file, actions: actions)
            panel.imagePage = imageView
            imageView.imageAlignment = .alignCenter
            imageView.imageScaling = .scaleProportionallyDown
            imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            imageView.setAccessibilityLabel(file.lastPathComponent)
            fill(fileContent, with: imageView, inset: 16)
            let scale = panel.backingScaleFactor
            let pixels = Int(max(panel.frame.width, panel.frame.height) * scale)
            imageLoad = Task { [weak self, weak imageView] in
                let bitmap = await ClipboardPreview.fileImageThumbnail(file, maxPixels: pixels)
                guard !Task.isCancelled, let self, let imageView else { return }
                if let bitmap {
                    imageView.image = NSImage(cgImage: bitmap, size: NSSize(width: CGFloat(bitmap.width) / scale,
                                                                           height: CGFloat(bitmap.height) / scale))
                } else {
                    imageView.removeFromSuperview()
                    self.displayWithQuickLook(file)
                }
            }
        } else {
            displayWithQuickLook(file)
        }
    }

    private func displayWithQuickLook(_ file: URL) {
        guard let fileContent else { return }
        if quickLook == nil, let view = QLPreviewView(frame: .zero, style: .normal) {
            view.autostarts = false
            view.shouldCloseWithWindow = true
            fill(fileContent, with: view)
            quickLook = view
        }
        quickLook?.previewItem = file as NSURL
        quickLook?.isHidden = false
    }

    private func fill(_ container: NSView, with view: NSView, inset: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset),
        ])
    }

    func dismiss() {
        guard let view = panel else { return }
        panel = nil
        if let localEvents { NSEvent.removeMonitor(localEvents) }
        if let globalEvents { NSEvent.removeMonitor(globalEvents) }
        if let ownerClosing { NotificationCenter.default.removeObserver(ownerClosing) }
        localEvents = nil
        globalEvents = nil
        ownerClosing = nil
        let parent = owner
        owner = nil
        imageLoad?.cancel()
        imageLoad = nil
        // Quick Look closes with its window. Keep its view attached through AppKit's close notification.
        view.requestClose = nil
        view.imagePage = nil
        view.close()
        parent?.removeChildWindow(view)
        view.contentView = nil
        quickLook = nil
        fileContent = nil
        files = []
        imageActions = nil
        readingWebpage = false
        let callback = closeAction
        closeAction = nil
        callback?()
    }

    private struct GalleryNavigation: View {
        @ObservedObject var preview: OutsideDismissPreview

        var body: some View {
            HStack(spacing: 8) {
                Button { preview.stepFile(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(preview.index == 0).accessibilityLabel("上一个附件")
                Text("\(preview.index + 1) / \(preview.files.count)").monospacedDigit()
                Button { preview.stepFile(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(preview.index + 1 >= preview.files.count).accessibilityLabel("下一个附件")
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
