import AppIntents
import CryptoKit
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum PhoneCaptureSource: String, AppEnum {
    case screenshot
    case clipboard

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "内容来源"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .screenshot: "最近一张截图",
        .clipboard: "当前剪贴板"
    ]

    private static let checkpointKey = "phone.quickCapture.lastHandled"
    @MainActor private static var lastObservation: (date: Date, count: Int)?
    @MainActor private static var collecting = false

    @MainActor
    static func observeClipboardCount() {
        // This is a sample of the revision. Reactivation time is not the time of a copy.
        lastObservation = (Date(), UIPasteboard.general.changeCount)
    }

    enum Outcome { case saved, alreadySaved, noChange }

    @MainActor
    static func capture(
        _ destination: PhoneCaptureDestination, source: Self? = nil, to store: CaptureStore
    ) async throws -> Outcome {
        guard !collecting else { throw PhoneCaptureError.busy }
        collecting = true
        defer { collecting = false }
        let triggeredAt = Date()
        // App Intents may run before the foreground transition has completed.
        for _ in 0..<40 where UIApplication.shared.applicationState != .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard UIApplication.shared.applicationState == .active else { throw CocoaError(.userCancelled) }
        let checkpoint = UserDefaults.standard.data(forKey: checkpointKey)
            .flatMap { try? JSONDecoder().decode(PhoneCaptureCheckpoint.self, from: $0) }
        var asset: PHAsset?
        var accessIssue: PhoneCaptureError?
        if source != .clipboard {
            do {
                asset = try await latestScreenshot()
            } catch let error as PhoneCaptureError {
                if source == .screenshot { throw error }
                if error != .noScreenshot { accessIssue = error }
            }
        }
        try Task.checkCancellation()
        let board = UIPasteboard.general
        let count = board.changeCount
        let hasClipboard = source != .screenshot && (board.hasStrings || board.hasURLs || board.hasImages ||
            board.types.contains { Self.isMovieType($0) || $0 == UTType.fileURL.identifier })
        let choice = source.map { $0 == .screenshot ? PhoneCaptureDecision.Choice.screenshot : .clipboard } ??
            PhoneCaptureDecision.choose(
                now: triggeredAt, screenshotID: asset?.localIdentifier, screenshotDate: asset?.creationDate,
                clipboardCount: count, hasClipboard: hasClipboard, previous: checkpoint, lastObservation: lastObservation
            )
        let route = PhoneCaptureDecision.route(choice, to: destination, now: triggeredAt,
            screenshotID: asset?.localIdentifier, clipboardCount: count, hasClipboard: hasClipboard, previous: checkpoint)
        var handled = PhoneCaptureCheckpoint(date: Date(), clipboardCount: count,
            screenshotID: asset?.localIdentifier ?? checkpoint?.screenshotID, source: choice)
        let material: PhoneCaptureMaterial
        switch route {
        case .alreadySaved:
            return .alreadySaved
        case .noChange, .read(.noChange):
            if let accessIssue { throw accessIssue }
            return .noChange
        case .reuse(let id):
            guard let checkpoint, let original = store.records.first(where: { $0.id == id }),
                  let saved = PhoneCaptureMaterial.reusing(original) else { return .noChange }
            guard original.category != (destination == .task ? .task : .collection) else { return .alreadySaved }
            material = saved
            handled = checkpoint
        case .read(.screenshot):
            guard let asset else { throw PhoneCaptureError.screenshotUnavailable }
            let data = try await imageData(for: asset)
            let title = asset.creationDate.map { "截图 · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "截图"
            material = try await image(data, title: title, origin: .phoneScreenshot, in: store.localDirectory)
        case .read(.clipboard):
            material = try await readClipboard(from: board, in: store.localDirectory)
            guard board.changeCount == count else { throw PhoneCaptureError.clipboardChanged }
        }
        try Task.checkCancellation()
        guard let record = material.save(to: destination, in: store, at: triggeredAt) else {
            throw PhoneCaptureError.saveFailed
        }
        handled.remember(record.id, for: destination)
        UserDefaults.standard.set(try JSONEncoder().encode(handled), forKey: checkpointKey)
        return .saved
    }

    private static func image(_ data: Data, title: String, origin: CaptureOrigin, in directory: URL) async throws -> PhoneCaptureMaterial {
        try await Task.detached(priority: .userInitiated) {
            try PhoneCaptureMaterial.image(data, title: title, origin: origin, in: directory)
        }.value
    }

    @MainActor
    private static func latestScreenshot() async throws -> PHAsset {
        var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if authorization == .notDetermined {
            authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        try Task.checkCancellation()
        guard authorization == .authorized || authorization == .limited else {
            throw PhoneCaptureError.photosAccess
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else {
            throw authorization == .limited ? PhoneCaptureError.noAccessibleScreenshot : PhoneCaptureError.noScreenshot
        }
        return asset
    }

    private static func imageData(for asset: PHAsset) async throws -> Data {
        let options = PHImageRequestOptions()
        options.version = .current
        options.isNetworkAccessAllowed = true
        let manager = PHImageManager.default()
        let results = AsyncThrowingStream<Data, Error> { continuation in
            let request = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if info?[PHImageCancelledKey] as? Bool == true {
                    continuation.finish(throwing: CancellationError())
                } else if let data, !data.isEmpty {
                    continuation.yield(data)
                    continuation.finish()
                } else {
                    continuation.finish(throwing: PhoneCaptureError.screenshotUnavailable)
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { manager.cancelImageRequest(request) }
            }
        }
        for try await data in results { return data }
        try Task.checkCancellation()
        throw PhoneCaptureError.screenshotUnavailable
    }

    @MainActor
    private static func readClipboard(from pasteboard: UIPasteboard, in directory: URL) async throws -> PhoneCaptureMaterial {
        // A copied movie can also offer a poster image or a caption.
        if let movieType = pasteboard.types.first(where: isMovieType),
           let provider = pasteboard.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(movieType) }) {
            let ext = UTType(movieType)?.preferredFilenameExtension ?? "mov"
            let suggested = provider.suggestedName.map { URL(fileURLWithPath: $0).lastPathComponent }
            let file: URL = try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: movieType) { temporary, error in
                    guard let temporary else {
                        continuation.resume(throwing: error ?? PhoneCaptureError.clipboardUnreadable)
                        return
                    }
                    let base = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? "剪贴板视频"
                    let name = AttachmentFileKind(URL(fileURLWithPath: base)) == .video ? base : base + "." + ext
                    // The provider removes its temporary file when this callback returns.
                    continuation.resume(with: Result { try keepMediaFile(temporary, named: name, in: directory) })
                }
            }
            return PhoneCaptureMaterial(text: file.lastPathComponent, attachment: .files([file]), origin: .phoneClipboard)
        }
        let fileURL = pasteboard.contains(pasteboardTypes: [UTType.fileURL.identifier])
            ? pasteboard.value(forPasteboardType: UTType.fileURL.identifier) as? URL : nil
        let url = fileURL ?? (pasteboard.hasURLs ? pasteboard.url : nil)
        if let url, url.isFileURL, [.video, .image].contains(AttachmentFileKind(url)) {
            let file = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var error: NSError?
                var copied: Result<URL, Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
                    copied = Result { try keepMediaFile(readable, named: url.lastPathComponent, in: directory) }
                }
                if let error { throw error }
                guard let copied else { throw PhoneCaptureError.clipboardUnreadable }
                return try copied.get()
            }.value
            return PhoneCaptureMaterial(text: file.lastPathComponent, attachment: .files([file]), origin: .phoneClipboard)
        }
        if pasteboard.hasImages {
            // Some apps also supply a caption or URL. Keep the actual image when one is available.
            for identifier in pasteboard.types where UTType(identifier)?.conforms(to: .image) == true {
                if let data = pasteboard.data(forPasteboardType: identifier),
                   let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
                    return try await image(data, title: "剪贴板图片", origin: .phoneClipboard, in: directory)
                }
            }
            guard let data = pasteboard.image?.pngData() else { throw PhoneCaptureError.clipboardUnreadable }
            return try await image(data, title: "剪贴板图片", origin: .phoneClipboard, in: directory)
        }
        let text = pasteboard.hasStrings ? pasteboard.string : nil
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return PhoneCaptureMaterial(text: text, link: url, origin: .phoneClipboard)
        }
        if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            return PhoneCaptureMaterial(text: url.absoluteString, link: url, origin: .phoneClipboard)
        }
        if pasteboard.numberOfItems == 0 || text != nil { throw PhoneCaptureError.clipboardEmpty }
        if pasteboard.hasStrings || (pasteboard.hasURLs && url == nil) { throw PhoneCaptureError.clipboardUnreadable }
        throw PhoneCaptureError.clipboardUnsupported
    }

    private static func isMovieType(_ identifier: String) -> Bool {
        guard let type = UTType(identifier) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    private static func keepMediaFile(_ source: URL, named name: String, in directory: URL) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw PhoneCaptureError.clipboardUnreadable
        }
        let manager = FileManager.default
        let root = directory.appendingPathComponent("Attachments/同步附件", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: stage) }
        try manager.copyItem(at: source, to: stage)
        let handle = try FileHandle(forReadingFrom: stage)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let folder = root.appendingPathComponent(digest, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(name)
        do { try manager.moveItem(at: stage, to: destination) }
        catch let error as CocoaError where error.code == .fileWriteFileExists { /* Same content already saved. */ }
        return destination
    }
}

private enum PhoneCaptureError: LocalizedError {
    case busy
    case photosAccess, noScreenshot, noAccessibleScreenshot, screenshotUnavailable
    case clipboardEmpty, clipboardUnsupported, clipboardUnreadable, clipboardChanged, saveFailed

    var errorDescription: String? {
        switch self {
        case .busy: "上一条内容正在保存。"
        case .photosAccess: "请在 iPhone 设置中允许 NowDot 访问照片，再保存截图。"
        case .noScreenshot: "相册里还没有截图。请先截屏并保存到照片。"
        case .noAccessibleScreenshot: "NowDot 可访问的照片中没有截图。请把截图加入允许访问的照片，或授予完整访问权限。"
        case .screenshotUnavailable: "未能读取这张截图。如果原图在 iCloud，请检查网络后重试。"
        case .clipboardEmpty: "剪贴板是空的。请先复制文字、链接或图片。"
        case .clipboardUnsupported: "请复制文字、网页链接、图片或视频，再存入 NowDot。"
        case .clipboardUnreadable: "未能读取剪贴板。请允许粘贴，再复制一次并重试。"
        case .clipboardChanged: "剪贴板内容已更新，请再试一次。"
        case .saveFailed: "NowDot 未能写入这条记录。请检查手机存储空间后重试。"
        }
    }
}
