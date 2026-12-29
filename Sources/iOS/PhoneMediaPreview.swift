import AVKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension Capture {
    var phonePreviewURL: URL? {
        if let link, link.host != nil, ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
            return link
        }
        return CaptureClassifier.foundLink(in: [phoneTitle, phoneBody, text].joined(separator: "\n"))
    }
}

struct PhoneWebArticle: View {
    let url: URL
    let savedTitle: String
    let height: CGFloat
    let showsHeading: Bool
    let compact: Bool
    let onPageTitle: (String?) -> Void
    @StateObject private var reader: PhoneWebReader
    @State private var expanded = false

    init(url: URL, savedTitle: String, height: CGFloat, showsHeading: Bool = true, compact: Bool = false,
         onPageTitle: @escaping (String?) -> Void = { _ in }) {
        self.url = url
        self.savedTitle = savedTitle
        self.height = height
        self.showsHeading = showsHeading
        self.compact = compact
        self.onPageTitle = onPageTitle
        _reader = StateObject(wrappedValue: PhoneWebReader(url: url))
    }

    private var heading: String {
        if savedTitle == url.absoluteString || savedTitle == url.host || savedTitle.isEmpty {
            return reader.title ?? url.host ?? url.absoluteString
        }
        return savedTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeading {
                Text(heading)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: 8) {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Text(url.host ?? url.absoluteString).lineLimit(1).truncationMode(.middle)
                        NevenActionIcon.external.image(16)
                    }
                    .font(.subheadline)
                    .foregroundStyle(PhonePalette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("打开原网页")
                .accessibilityValue(url.host ?? url.absoluteString)
                Spacer()
                Button { switchViewport(to: true) } label: {
                    NevenActionIcon.expand.image(19)
                        .foregroundStyle(PhonePalette.icon)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("放大网页")
                .accessibilityIdentifier("phoneExpandWeb")
            }
            viewport(fullScreen: false)
                .frame(height: height)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(PhonePalette.line, lineWidth: 0.5).allowsHitTesting(false) }
                // Keep the loaded page and its scroll position while typing.
                .frame(height: compact ? 0 : height, alignment: .top)
                .clipped()
                .allowsHitTesting(!compact)
                .accessibilityHidden(compact)
        }
        .onChange(of: reader.title, initial: true) { _, title in onPageTitle(title) }
        .fullScreenCover(isPresented: $expanded, onDismiss: { reader.restoreAfterMove() }) {
            NavigationStack {
                viewport(fullScreen: true)
                    .navigationTitle(heading)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("收起") { switchViewport(to: false) }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Link(destination: url) { NevenActionIcon.external.label("打开原网页") }
                        }
                    }
            }
        }
    }

    private func switchViewport(to full: Bool) {
        Task {
            await reader.captureBeforeMove()
            expanded = full
        }
    }

    private func viewport(fullScreen: Bool) -> some View {
        ZStack {
            WebViewport(reader: reader, fullScreen: fullScreen)
            if reader.failed {
                VStack(spacing: 10) {
                    Text("网页暂时无法预览").foregroundStyle(.secondary)
                    HStack(spacing: 22) {
                        Button("重试", action: reader.load)
                        Link("打开原网页", destination: url)
                    }.buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PhonePalette.surface)
            } else if reader.loading {
                ProgressView().allowsHitTesting(false).accessibilityLabel("正在加载网页")
            }
        }
    }
}

@MainActor
private final class PhoneWebReader: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var title: String?
    @Published var loading = true
    @Published var failed = false
    let webView: WKWebView
    let url: URL
    weak var inlineHost: UIView?
    weak var fullHost: UIView?
    private var activeNavigation: WKNavigation?
    private var transferOffset: CGPoint?
    private var restoreTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(source: collectionReadingPositionScript,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        load()
    }

    func load() {
        failed = false
        loading = true
        activeNavigation = webView.load(URLRequest(url: url, timeoutInterval: 25))
    }

    func captureBeforeMove() async {
        restoreTask?.cancel()
        transferOffset = webView.scrollView.contentOffset
        _ = try? await webView.evaluateJavaScript("globalThis.suishouCaptureReadingPosition?.()",
                                                  in: nil, contentWorld: .defaultClient)
    }

    func restoreAfterMove() {
        guard let offset = transferOffset else { return }
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            // UIKit may restore the underlying view's old offset at the end of a
            // full-screen transition, after WebKit has already resized its viewport.
            for delay in [0, 100, 180, 220] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                let scroll = webView.scrollView
                if scroll.isTracking || scroll.isDragging { return }
                guard webView.window != nil, webView.bounds.height > 1 else { continue }
                scroll.setContentOffset(offset, animated: false)
                _ = try? await webView.evaluateJavaScript("globalThis.suishouRestoreReadingPosition?.()",
                                                           in: nil, contentWorld: .defaultClient)
            }
        }
    }

    func mount() {
        guard let host = fullHost ?? inlineHost, webView.superview !== host else { return }
        webView.removeFromSuperview()
        webView.frame = host.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(webView)
        restoreAfterMove()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, !action.shouldPerformDownload else { return .cancel }
        if action.navigationType == .linkActivated && action.targetFrame?.isMainFrame != false {
            await UIApplication.shared.open(url)
            return .cancel
        }
        return action.targetFrame == nil ? .cancel : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        guard response.canShowMIMEType, let http = response.response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode), http.statusCode != 204, http.statusCode != 205 else {
            loading = false
            failed = true
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard activeNavigation === navigation else { return }
        loading = false
        let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pageTitle, !pageTitle.isEmpty, pageTitle != url.absoluteString { title = pageTitle }
    }

    private func finishWithError(_ navigation: WKNavigation?) {
        guard activeNavigation === navigation else { return }
        loading = false
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishWithError(navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishWithError(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        failed = true
    }
}

private struct WebViewport: UIViewRepresentable {
    let reader: PhoneWebReader
    let fullScreen: Bool

    func makeCoordinator() -> PhoneWebReader { reader }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        if fullScreen { reader.fullHost = host }
        else { reader.inlineHost = host }
        reader.mount()
        return host
    }

    func updateUIView(_ view: UIView, context: Context) {}

    static func dismantleUIView(_ view: UIView, coordinator: PhoneWebReader) {
        if coordinator.fullHost === view { coordinator.fullHost = nil }
        if coordinator.inlineHost === view { coordinator.inlineHost = nil }
        coordinator.mount()
    }
}

struct PhonePreviewImage: View {
    enum Source: Hashable, Sendable {
        case data(Data), file(URL)

        private func imageSource() -> CGImageSource? {
            switch self {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let file): CGImageSourceCreateWithURL(file as CFURL, nil)
            }
        }

        func thumbnail(maxPixels: Int = 1536) -> UIImage? {
            guard let source = imageSource() else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
        }

        func originalImage() -> UIImage? {
            switch self {
            case .file(let url): UIImage(contentsOfFile: url.path)
            case .data(let bytes): UIImage(data: bytes)
            }
        }

    }

    let source: Source
    let height: CGFloat
    var compact = false
    var imagePixelLimit = 2560
    @State private var thumbnail: UIImage?
    @State private var expanded = false
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 6) {
            if let thumbnail {
                Button { expanded = true } label: {
                    Image(uiImage: thumbnail).resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: compact ? height : nil)
                        .clipped()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大图片")
                .accessibilityIdentifier("phoneExpandImage")
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: compact ? 44 : 80)
                    .accessibilityLabel("正在读取图片")
            } else {
                if compact {
                    Button { attempt += 1 } label: {
                        NevenActionIcon.refresh.control()
                    }
                        .accessibilityLabel("重试读取图片")
                } else {
                    NevenActionIcon.photo.label("这张图片暂时无法读取")
                    Button("重试") { attempt += 1 }.buttonStyle(.borderless)
                }
            }
        }
        .task(id: source) { await loadThumbnail() }
        .onChange(of: attempt) { _, _ in Task { await loadThumbnail() } }
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                PhoneOriginalImage(source: source)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { expanded = false }
                                .accessibilityIdentifier("phoneCloseImage")
                        }
                    }
                    .navigationBarTitleDisplayMode(.inline)
            }
        }

    }

    private func loadThumbnail() async {
        loading = true
        let maxPixels = compact ? 360 : imagePixelLimit
        let image = await Task.detached(priority: .userInitiated) { source.thumbnail(maxPixels: maxPixels) }.value
        guard !Task.isCancelled else { return }
        thumbnail = image
        loading = false
    }
}

private struct PhoneOriginalImage: View {
    let source: PhonePreviewImage.Source
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                ZoomableImage(image: image)
                    .accessibilityLabel("原图")
                    .accessibilityHint("双指或双击缩放")
            } else if failed {
                Text("原图暂时无法读取").foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: source) {
            let result = await Task.detached(priority: .userInitiated) { source.originalImage() }.value
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
        .toolbar {
            if let image {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.image = image
                        PhoneFeedback.confirm()
                    } label: { NevenActionIcon.copy.label("复制图片") }
                    .accessibilityIdentifier("phoneCopyImage")
                }
            }
        }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView(image: image) }
    func updateUIView(_ view: ImageScrollView, context: Context) {}

    final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
        private let photo: UIImageView
        private var fittedBounds = CGSize.zero

        init(image: UIImage) {
            photo = UIImageView(image: image)
            super.init(frame: .zero)
            delegate = self
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            photo.frame = CGRect(origin: .zero, size: image.size)
            contentSize = image.size
            addSubview(photo)
            let gesture = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            gesture.numberOfTapsRequired = 2
            addGestureRecognizer(gesture)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = photo.image?.size, size.width > 0, size.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            if fittedBounds != bounds.size {
                fittedBounds = bounds.size
                let fit = min(bounds.width / size.width, bounds.height / size.height)
                maximumZoomScale = max(1, fit * 8)
                minimumZoomScale = fit
                setZoomScale(fit, animated: false)
            }
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            let insets = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != insets { contentInset = insets }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale + 0.01 {
                setZoomScale(minimumZoomScale, animated: true)
                return
            }
            let point = gesture.location(in: photo)
            let scale = min(maximumZoomScale, minimumZoomScale * 3)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }
}

struct PhonePreviewFile: View {
    let url: URL
    let height: CGFloat
    let localDirectory: URL
    @ObservedObject var sync: CaptureFolderSync
    var compact = false
    var imagePixelLimit = 2560
    @State private var resolvedURL: URL?
    @State private var loading = true
    @State private var message = ""
    @State private var attempt = 0
    @State private var document: URL?

    var body: some View {
        Group {
            if let url = resolvedURL {
                switch AttachmentFileKind(url) {
                case .image:
                    PhonePreviewImage(source: .file(url), height: height, compact: compact, imagePixelLimit: imagePixelLimit)
                case .video:
                    if compact { PhoneVideoAttachmentThumbnail(url: url, height: height) }
                    else { PhonePreviewVideo(url: url, height: height) }
                case .audio, .document:
                    Button { document = url } label: {
                        (AttachmentFileKind(url) == .audio ? NevenActionIcon.waveform : .document).label(url.lastPathComponent)
                            .font(compact ? .footnote : .body)
                            .lineLimit(compact ? 2 : nil)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: compact ? 44 : nil, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                    .accessibilityIdentifier("phonePreviewAttachmentFile")
                }
            } else if compact {
                if loading {
                    ProgressView().accessibilityLabel("正在读取" + url.lastPathComponent)
                } else {
                    Button { attempt += 1 } label: {
                        NevenActionIcon.warning.label(url.lastPathComponent)
                            .font(.caption).lineLimit(2)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(message + "。点按重试。")
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(url.lastPathComponent).font(.subheadline).lineLimit(2)
                    if loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取原件…")
                        }
                    } else {
                        Text(message)
                        Button("重试") { attempt += 1 }
                            .buttonStyle(.borderless)
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { document != nil }, set: { if !$0 { document = nil } })) {
            if let document {
                NavigationStack {
                    PhoneDocumentPreview(url: document)
                        .navigationTitle(document.lastPathComponent)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { self.document = nil }
                                    .accessibilityIdentifier("phoneCloseAttachmentFile")
                            }
                            ToolbarItem(placement: .primaryAction) {
                                ShareLink(item: document)
                            }
                        }
                }
            }
        }
        .task(id: attempt) { await resolveFile() }
        .onChange(of: sync.state) { _, new in
            guard case .finished = new, resolvedURL == nil else { return }
            Task {
                if await Self.fileStatus(url) == .local { resolvedURL = url }
            }
        }
    }

    private enum FileStatus { case local, cloud, unavailable, downloadFailed }

    private static func fileStatus(_ file: URL) async -> FileStatus {
        await Task.detached(priority: .utility) {
            guard file.isFileURL else { return .unavailable }
            let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey])
            if values?.ubiquitousItemDownloadingStatus != .notDownloaded,
               FileManager.default.isReadableFile(atPath: file.path) { return .local }
            if values?.ubiquitousItemDownloadingError != nil { return .downloadFailed }
            return values?.isUbiquitousItem == true ? .cloud : .unavailable
        }.value
    }

    private func resolveFile() async {
        let status = await Self.fileStatus(url)
        if status == .local {
            resolvedURL = url
            return
        }
        loading = true
        let file = url
        let directory = localDirectory
        let relocated = await Task.detached(priority: .utility) {
            CaptureFolderExchange.relocatedImportedFile(for: file, localDirectory: directory) ??
                CaptureFolderExchange.relocatedCachedFile(for: file, localDirectory: directory)
        }.value
        guard !Task.isCancelled else { return }
        if let relocated { resolvedURL = relocated; return }

        let cloud = status == .cloud || status == .downloadFailed
        if cloud {
            do {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.startDownloadingUbiquitousItem(at: file)
                }.value
            } catch {
                message = "原件暂时无法下载，请检查 iCloud 云盘后重试。"
                loading = false
                return
            }
        } else if sync.folderName != nil {
            if sync.state != .syncing { sync.syncNow() }
        } else {
            message = "本机没有这份原件，可开启 iCloud 同步后重试。"
            loading = false
            return
        }
        // A provider can materialize the same URL without updating the record.
        for _ in 0..<120 {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            let state = await Self.fileStatus(file)
            if state == .local { resolvedURL = file; break }
            if cloud ? state == .downloadFailed : sync.state != .syncing { break }
        }
        message = "原件暂时不可用，请检查同步状态后重试。"
        loading = false
    }
}

private struct PhoneDocumentPreview: UIViewControllerRepresentable {
    let url: URL

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let item: NSURL

        init(url: URL) { item = url as NSURL }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            item
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

private struct VideoPlayBadge: View {
    let diameter: CGFloat

    var body: some View {
        NevenActionIcon.play.image(Int(diameter * 0.66))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(.black.opacity(0.55), in: Circle())
            .accessibilityHidden(true)
    }
}

private struct PhoneVideoAttachmentThumbnail: View {
    let url: URL
    let height: CGFloat
    @State private var poster: UIImage?
    @State private var expanded = false

    var body: some View {
        Button { expanded = true } label: {
            ZStack {
                if let poster {
                    Image(uiImage: poster).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VideoPlayBadge(diameter: 26)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(.black)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放视频 " + url.lastPathComponent)
        .accessibilityIdentifier("phonePlayVideo")
        .task(id: url) { poster = await videoPoster(url, maxPixels: 360) }
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                GeometryReader { geometry in
                    PhonePreviewVideo(url: url, height: geometry.size.height, playsOnOpen: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                }
                .navigationTitle(url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { expanded = false } }
                }
            }
        }
    }
}

private func videoPoster(_ url: URL, maxPixels: CGFloat) async -> UIImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
    let image = try? await generator.image(at: .zero)
    guard !Task.isCancelled, let image else { return nil }
    return UIImage(cgImage: image.image)
}

private struct PhonePreviewVideo: View {
    let url: URL
    let height: CGFloat
    var playsOnOpen = false
    @State private var poster: UIImage?
    @State private var player: AVPlayer?
    @State private var playbackFailed = false
    @State private var systemPreview: URL?

    var body: some View {
        ZStack {
            if let player, let item = player.currentItem, !playbackFailed {
                PhoneMovieController(player: player)
                    .accessibilityIdentifier("phoneVideoPlayer")
                    .onReceive(item.publisher(for: \.status)) { status in
                        if status == .failed { playbackFailed = true }
                    }
            } else if playbackFailed {
                VStack(spacing: 10) {
                    Text("这个视频暂时无法播放").foregroundStyle(.white)
                    Button("系统预览") { systemPreview = url }.buttonStyle(.borderedProminent)
                }
            } else {
                if let poster { Image(uiImage: poster).resizable().scaledToFit() }
                Button(action: play) {
                    VideoPlayBadge(diameter: 48)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放视频")
                .accessibilityIdentifier("phonePlayVideo")
            }
        }
        .aspectRatio(poster.map { $0.size.width / max(1, $0.size.height) } ?? 16.0 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: height)
        .background(.black)
        .clipShape(.rect(cornerRadius: 10))
        .quickLookPreview($systemPreview)
        .task(id: url) { poster = await videoPoster(url, maxPixels: 1200) }
        .onAppear { if playsOnOpen, player == nil { play() } }
        .onDisappear { player?.pause() }
    }

    private func play() {
        let newPlayer = AVPlayer(url: url)
        player = newPlayer
        newPlayer.play()
    }
}

private struct PhoneMovieController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
