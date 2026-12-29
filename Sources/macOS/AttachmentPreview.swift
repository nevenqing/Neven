import AppKit
import AVFoundation
import AVKit
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Both the inline tile and the AppKit gallery act on the original attachment.
@MainActor
struct AttachmentImageActions: View {
    enum Command: String, Identifiable {
        case copy = "复制", file = "复制文件", reveal = "在 Finder 中显示", remove = "移除附件"
        var id: Self { self }
        var icon: NevenActionIcon {
            switch self {
            case .copy: .copy
            case .file: .document
            case .reveal: .folder
            case .remove: .remove
            }
        }
    }

    let copyImage: () -> Void
    var copyFile: (() -> Void)?
    var reveal: (() -> Void)?
    var remove: (() -> Void)?

    var commands: [Command] {
        var result: [Command] = [.copy]
        if copyFile != nil { result.append(.file) }
        if reveal != nil { result.append(.reveal) }
        if remove != nil { result.append(.remove) }
        return result
    }

    func perform(_ command: Command) {
        switch command {
        case .copy: copyImage()
        case .file: copyFile?()
        case .reveal: reveal?()
        case .remove: remove?()
        }
    }

    var body: some View {
        ForEach(commands) { command in
            if #available(macOS 15, *), copyFile != nil {
                if command == .copy {
                    button(.copy).modifierKeyAlternate(.option) { button(.file) }
                } else if command != .file { button(command) }
            } else { button(command) }
        }
    }

    private func button(_ command: Command) -> some View {
        command.icon.button(command.rawValue, role: command == .remove ? .destructive : nil) { perform(command) }
    }
}

@MainActor
struct AttachmentPreview: View {
    let attachment: CaptureAttachment
    var mediaBounds: CGSize?
    var leadingAudio: URL? = nil
    var onRemove: ((Int) -> Void)? = nil

    @State private var showAll = false
    @State private var previewError = false
    @State private var copyError = false
    @State private var inlineVideo: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch attachment {
            case .image(let data):
                AttachmentMediaTile(source: .data(data), bounds: mediaBounds ?? Self.standardBounds,
                                    fillsWidth: mediaBounds != nil) { previewImage(data) }
                    .contextMenu { inlineImageActions(data) }
            case .files(let files):
                if files.isEmpty {
                    unavailable("附件", reason: "找不到可用文件")
                } else if let mediaBounds {
                    detailFiles(files, bounds: mediaBounds)
                } else {
                    attachmentRows(displayOrder(files), files: files, limit: 3)
                }
            }
            if previewError {
                Text("无法预览，请检查附件是否仍在本机。")
                    .font(.caption).foregroundStyle(SuishouTheme.overdue)
            }
            if copyError {
                Text("无法复制附件，请检查文件后重试。")
                    .font(.caption).foregroundStyle(SuishouTheme.overdue)
            }
        }
        .onChange(of: attachment) { _, _ in
            showAll = false
            previewError = false
            copyError = false
            inlineVideo = nil
        }
    }

    private static let standardBounds = CGSize(width: 352, height: 238)

    private struct MediaID: Hashable {
        let index: Int
        let url: URL
    }

    @ViewBuilder
    private func detailFiles(_ files: [URL], bounds: CGSize) -> some View {
        let indices = displayOrder(files)
        let media = indices.filter { AttachmentFileKind.supportsVisualPreview(files[$0]) }
        let mediaSet = Set(media)
        let other = indices.filter { !mediaSet.contains($0) }
        let leading = other.first.flatMap { files[$0] == leadingAudio ? $0 : nil }

        if let leading {
            fileRow(files[leading], index: leading)
        }
        if media.count == 1, let first = media.first {
            mediaTile(files[first], index: first, bounds: bounds, fillsWidth: true)
        } else if media.count > 1 {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(media, id: \.self) { index in
                        let tileBounds = CGSize(width: bounds.width * 0.84, height: bounds.height)
                        mediaTile(files[index], index: index, bounds: tileBounds, fillsWidth: false)
                    }
                }
                .frame(height: bounds.height, alignment: .top)
            }
            .accessibilityLabel("媒体附件")
        }
        attachmentRows(other.filter { $0 != leading }, files: files, limit: 1)
    }

    private func displayOrder(_ files: [URL]) -> [Int] {
        guard let leadingAudio, let first = files.firstIndex(of: leadingAudio), first != 0 else {
            return Array(files.indices)
        }
        return [first] + files.indices.filter { $0 != first }
    }

    @ViewBuilder
    private func attachmentRows(_ indices: [Int], files: [URL], limit: Int) -> some View {
        ForEach(indices.prefix(showAll ? indices.count : limit), id: \.self) { index in
            fileRow(files[index], index: index)
        }
        if indices.count > limit {
            Button(showAll ? "收起附件" : "显示其余 \(indices.count - limit) 个附件") { showAll.toggle() }
                .buttonStyle(.link)
                .font(.caption)
        }
    }

    @ViewBuilder
    private func removeAction(index: Int) -> some View {
        if let onRemove {
            NevenActionIcon.remove.button("移除附件", role: .destructive) { onRemove(index) }
        }
    }

    @ViewBuilder
    private func mediaTile(_ source: URL, index: Int, bounds: CGSize, fillsWidth: Bool) -> some View {
        if let url = Self.readableFile(source) {
            let isVideo = AttachmentFileKind(url) == .video
            if inlineVideo == index && isVideo {
                VStack(alignment: .leading, spacing: 4) {
                    AttachmentVideoPlayer(url: url, height: min(max(64, bounds.height - 28), bounds.width * 0.72),
                                          copy: { copyFile(url) }) {
                        showInFinder(url)
                    }
                    HStack {
                        Button("收起播放") { inlineVideo = nil }
                        Spacer()
                        Button("放大预览") { previewGallery(startingAt: index) }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
                .frame(width: bounds.width)
                .contextMenu { fileActions(url, index: index) }
            } else {
                AttachmentMediaTile(source: .file(url), bounds: bounds, fillsWidth: fillsWidth) {
                    previewGallery(startingAt: index)
                }
                // Synced duplicates may share the same on-disk asset.
                .id(MediaID(index: index, url: url))
                .contextMenu { fileActions(url, index: index, canPlayInline: isVideo) }
            }
        } else {
            unavailable(source.lastPathComponent, reason: "文件在本机不可用")
                .frame(maxWidth: bounds.width)
                .contextMenu { removeAction(index: index) }
        }
    }

    @ViewBuilder
    private func fileRow(_ source: URL, index: Int) -> some View {
        if let url = Self.readableFile(source) {
            switch AttachmentFileKind(url) {
            case .image:
                mediaTile(url, index: index, bounds: Self.standardBounds, fillsWidth: false)
            case .audio:
                AttachmentAudioControls(url: url, title: leadingAudio == source ? "录音" : source.lastPathComponent) { showInFinder(url) }
                    .id(url)
                    .contextMenu { fileActions(url, index: index) }
            case .video:
                AttachmentVideoPlayer(url: url, height: 176, copy: { copyFile(url) }) { showInFinder(url) }
                    .contextMenu { fileActions(url, index: index) }
            case .document:
                fileButton(url, icon: "doc", actionTitle: "预览文档") { previewFile(url) }
                    .contextMenu { fileActions(url, index: index) }
            }
        } else {
            unavailable(source.lastPathComponent.isEmpty ? "附件" : source.lastPathComponent, reason: "文件在本机不可用")
                .contextMenu { removeAction(index: index) }
        }
    }

    @ViewBuilder
    private func fileActions(_ url: URL, index: Int, canPlayInline: Bool = false) -> some View {
        if AttachmentFileKind(url) == .image {
            imageActions(url, index: index)
        } else {
            NevenActionIcon.copy.button("复制") { copyFile(url) }
            if canPlayInline {
                Button("在详情中播放") { inlineVideo = index }
            }
            NevenActionIcon.folder.button("在 Finder 中显示") { showInFinder(url) }
            removeAction(index: index)
        }
    }

    private func inlineImageActions(_ data: Data) -> AttachmentImageActions {
        AttachmentImageActions(copyImage: { copyError = !AttachmentPasteboard.writeImage(data) },
                               remove: onRemove.map { remove in { remove(0) } })
    }

    private func imageActions(_ url: URL, index: Int) -> AttachmentImageActions {
        AttachmentImageActions(copyImage: { copyError = !AttachmentPasteboard.writeImage(at: url) },
                               copyFile: { copyFile(url) }, reveal: { showInFinder(url) },
                               remove: onRemove.map { remove in { remove(index) } })
    }

    private func copyFile(_ url: URL) {
        copyError = !AttachmentPasteboard.writeFile(url)
    }

    private func fileButton(_ url: URL, icon: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Button(action: action) {
                Label { Text(url.lastPathComponent) } icon: { NevenActionIcon.named(icon, size: 16) }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(actionTitle) \(url.lastPathComponent)")
            .help(actionTitle)
            Button { showInFinder(url) } label: { NevenActionIcon.folder.image(16) }
                .buttonStyle(.plain)
                .foregroundStyle(SuishouTheme.muted)
                .accessibilityLabel("在 Finder 中显示 \(url.lastPathComponent)")
                .help("在 Finder 中显示")
        }
        .font(.caption)
        .padding(8)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    private func unavailable(_ title: String, reason: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(reason).font(.caption2)
            }
        } icon: {
            NevenActionIcon.warning.image(16)
        }
        .font(.caption)
        .foregroundStyle(SuishouTheme.muted)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    nonisolated static func readableFile(_ source: URL) -> URL? {
        guard source.isFileURL, source.host.map({ $0.isEmpty || $0 == "localhost" }) != false else { return nil }
        let url = source.resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isReadableKey, .isPackageKey]),
              values.volumeIsLocal == true, values.isReadable == true else { return nil }
        var metadata = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in path.map { Darwin.lstat($0, &metadata) } ?? -1 }) == 0,
              metadata.st_flags & UInt32(SF_DATALESS) == 0,
              metadata.st_mode & S_IFMT == S_IFREG || values.isPackage == true else { return nil }
        return url
    }

    private func previewImage(_ data: Data) {
        previewError = false
        do {
            let url = try ClipboardPreview.temporaryImageFile(data, type: nil)
            OutsideDismissPreview.shared.show(files: [url], imageActions: { _ in inlineImageActions(data) },
                                              parent: NSApp.keyWindow) {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        } catch {
            previewError = true
        }
    }

    private func previewGallery(startingAt selected: Int) {
        guard case let .files(sources) = attachment else { return }
        let media = Self.galleryEntries(sources)
        guard let page = media.firstIndex(where: { $0.index == selected }) else { previewError = true; return }
        previewError = false
        OutsideDismissPreview.shared.show(files: media.map(\.url), initialIndex: page, imageActions: { page in
            let entry = media[page]
            return imageActions(entry.url, index: entry.index)
        }, parent: NSApp.keyWindow)
    }

    // Audio, unavailable files and other non-gallery entries still count in the record.
    static func galleryEntries(_ files: [URL]) -> [(index: Int, url: URL)] {
        files.enumerated().compactMap { index, source in
            guard let file = readableFile(source), AttachmentFileKind.supportsVisualPreview(file) else { return nil }
            return (index, file)
        }
    }

    private func previewFile(_ url: URL) {
        let preview = ClipboardPreview.previewFiles([url])
        previewError = preview.files.isEmpty
        guard !preview.files.isEmpty else {
            if let folder = preview.temporaryDirectory { try? FileManager.default.removeItem(at: folder) }
            return
        }
        OutsideDismissPreview.shared.show(files: preview.files, parent: NSApp.keyWindow) {
            if let folder = preview.temporaryDirectory { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func showInFinder(_ url: URL) {
        guard let file = Self.readableFile(url) else {
            previewError = true
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

@MainActor
enum AttachmentPasteboard {
    static func writeImage(_ data: Data, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let item = imageItem(data) else { return false }
        return write(item, to: pasteboard)
    }

    // Image destinations must not receive a file URL, especially a temporary
    // gallery URL which stops existing as soon as the preview is dismissed.
    static func writeImage(at url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let file = AttachmentPreview.readableFile(url),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return writeImage(data, to: pasteboard)
    }

    static func writeFile(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let file = AttachmentPreview.readableFile(url) else { return false }
        return write(file as NSURL, to: pasteboard)
    }

    private static func imageItem(_ data: Data) -> NSPasteboardItem? {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0,
              let format = CGImageSourceGetType(image) else { return nil }
        let type = NSPasteboard.PasteboardType(format as String)
        let item = NSPasteboardItem()
        item.setData(data, forType: type)
        if type != .png, type != .tiff,
           let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        return item
    }

    private static func write(_ item: any NSPasteboardWriting, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}

@MainActor
private struct AttachmentMediaTile: View {
    enum Source: Hashable {
        case data(Data)
        case file(URL)

        var title: String {
            switch self {
            case .data: "图片"
            case .file(let url): url.lastPathComponent
            }
        }

        var isVideo: Bool {
            if case .file(let url) = self { return AttachmentFileKind(url) == .video }
            return false
        }

        var previewTitle: String {
            if isVideo { return "放大并播放视频" }
            if case .file(let url) = self, AttachmentFileKind(url) == .document { return "放大预览文档" }
            return "查看大图"
        }

        var symbol: String {
            if isVideo { return "film" }
            if case .file(let url) = self, AttachmentFileKind(url) == .document { return "doc.richtext" }
            return "photo"
        }

        @MainActor
        func thumbnail(maxPixels: Int) async -> NSImage? {
            switch self {
            case .data(let data):
                return await ClipboardPreview.imageThumbnail(data, maxPixels: maxPixels)
            case .file(let url):
                if isVideo {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
                    if let frame = try? await generator.image(at: .zero) {
                        return NSImage(cgImage: frame.image, size: CGSize(width: frame.image.width, height: frame.image.height))
                    }
                }
                return await ClipboardPreview.fileThumbnail([url], maxPixels: maxPixels)?.image
            }
        }
    }

    let source: Source
    let bounds: CGSize
    let fillsWidth: Bool
    let open: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: NSImage?

    private struct Request: Hashable {
        let source: Source
        let pixels: Int
    }

    private var fitted: CGSize {
        let size = thumbnail?.size ?? CGSize(width: 16, height: source.isVideo ? 9 : 12)
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    }

    private var request: Request {
        let pixels = max(bounds.width, bounds.height) * displayScale
        return Request(source: source, pixels: max(128, Int(ceil(pixels / 128)) * 128))
    }

    var body: some View {
        let size = fitted
        Button(action: open) {
            ZStack {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                        .frame(width: size.width, height: size.height)
                } else {
                    NevenActionIcon.named(source.symbol)
                        .foregroundStyle(SuishouTheme.muted)
                }
                if source.isVideo {
                    NevenActionIcon.play.image(22)
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(.black.opacity(0.62), in: Circle())
                }
            }
            .frame(width: fillsWidth ? bounds.width : size.width, height: max(48, size.height))
            .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.previewTitle + " " + source.title)
        .accessibilityIdentifier("detailMediaPreview")
        .help(source.previewTitle + " · " + source.title)
        .task(id: request) { @MainActor in
            let current = request
            let result = await current.source.thumbnail(maxPixels: current.pixels)
            if !Task.isCancelled { thumbnail = result }
        }
    }
}

@MainActor
private struct AttachmentAudioControls: View {
    let url: URL
    let title: String
    let reveal: () -> Void
    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    @State private var scrubbing = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var failed = false

    private var playbackTime: String {
        let elapsed = position == duration ? position : position.rounded(.down)
        let total = duration > 0 ? IdeaAudio.durationText(duration) : "–:––"
        return IdeaAudio.durationText(elapsed) + " / " + total
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button(action: togglePlayback) {
                    (isPlaying ? NevenActionIcon.pause : .play).image(16)
                        .frame(width: 22, height: 20)
                        .foregroundStyle(SuishouTheme.accent)
                }
                .buttonStyle(.plain)
                .disabled(failed)
                .accessibilityLabel(isPlaying ? "暂停音频" : "播放音频")
                Text(title).lineLimit(1).truncationMode(.middle).help(url.lastPathComponent)
                Spacer(minLength: 4)
                if failed {
                    Button("在 Finder 中显示", action: reveal).buttonStyle(.link)
                } else {
                    Text(verbatim: playbackTime)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(SuishouTheme.muted)
                        .fixedSize()
                }
            }
            if failed {
                Text("无法播放音频").font(.caption2).foregroundStyle(SuishouTheme.muted)
            } else {
                Slider(value: Binding(get: { position }, set: { seek($0) }), in: 0...(duration > 0 ? duration : 1), onEditingChanged: { editing in
                    scrubbing = editing
                    if !editing { player?.currentTime = position }
                }) { Text("音频进度") }
                .labelsHidden()
                .controlSize(.mini)
                .disabled(duration <= 0)
            }
        }
        .font(.caption)
        .padding(8)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityIdentifier("ideaAudioPlayer")
        .task { await readDuration() }
        .task(id: isPlaying) { if isPlaying { await trackPlayback() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in pause() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in pause() }
        .onDisappear {
            pause()
            player = nil
            scrubbing = false
        }
    }

    private func readDuration() async {
        guard duration == 0, !failed else { return }
        do {
            let seconds = try await AVURLAsset(url: url).load(.duration).seconds
            guard !Task.isCancelled else { return }
            if seconds.isFinite, seconds > 0 {
                duration = seconds
            } else if player == nil {
                failed = true
            }
        } catch {
            if !Task.isCancelled, player == nil { failed = true }
        }
    }

    private func togglePlayback() {
        if isPlaying {
            pause()
            return
        }
        guard let file = AttachmentPreview.readableFile(url) else { failed = true; return }
        do {
            let audio = try player ?? AVAudioPlayer(contentsOf: file)
            guard audio.duration.isFinite, audio.duration > 0 else { failed = true; return }
            player = audio
            duration = audio.duration
            if position >= duration { position = 0 }
            audio.currentTime = position
            isPlaying = audio.play()
            failed = !isPlaying
        } catch {
            failed = true
        }
    }

    private func pause() {
        if isPlaying, let player {
            player.pause()
            if !scrubbing { position = player.currentTime }
        }
        isPlaying = false
    }

    private func seek(_ seconds: Double) {
        position = min(max(0, seconds), duration)
        if !scrubbing { player?.currentTime = position }
    }

    private func trackPlayback() async {
        while isPlaying, let player {
            do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            guard !Task.isCancelled, isPlaying else { return }
            if player.isPlaying {
                if !scrubbing { position = player.currentTime }
            } else {
                if !scrubbing { position = duration }
                isPlaying = false
            }
        }
    }

}

@MainActor
struct AttachmentVideoPlayer: View {
    let url: URL
    var height: CGFloat? = nil
    var copy: (() -> Void)? = nil
    let reveal: () -> Void
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        Group {
            if let player {
                NativeAttachmentMovie(player: player, copy: copy)
            } else if failed {
                HStack {
                    NevenActionIcon.warning.label("无法播放视频")
                    Spacer()
                    Button("在 Finder 中显示", action: reveal).buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(SuishouTheme.muted)
                .padding(8)
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("正在加载视频")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: height == nil ? .infinity : nil)
        .frame(height: height)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task { await loadVideo() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in player?.pause() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in player?.pause() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in player?.pause() }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func loadVideo() async {
        guard let file = AttachmentPreview.readableFile(url) else { failed = true; return }
        do {
            let asset = AVURLAsset(url: file)
            let playable = try await asset.load(.isPlayable)
            guard !Task.isCancelled else { return }
            if playable {
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            } else {
                failed = true
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct NativeAttachmentMovie: NSViewRepresentable {
    let player: AVPlayer
    let copy: (() -> Void)?

    final class Coordinator: NSObject {
        var copy: (() -> Void)?

        @objc func copyAttachment() { copy?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        if copy != nil {
            let menu = NSMenu()
            let item = NSMenuItem(title: "复制", action: #selector(Coordinator.copyAttachment), keyEquivalent: "")
            item.target = context.coordinator
            item.image = NevenActionIcon.copy.template(16)
            menu.addItem(item)
            view.menu = menu
        }
        context.coordinator.copy = copy
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        context.coordinator.copy = copy
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player = nil
    }
}
