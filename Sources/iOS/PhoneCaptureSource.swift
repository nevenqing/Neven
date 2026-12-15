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

    @MainActor
    static func saveAutomatically(to store: CaptureStore) async throws -> Self? {
        guard !collecting else { throw PhoneCaptureError.busy }
        collecting = true
        defer { collecting = false }

        let triggeredAt = Date()
        let checkpoint = UserDefaults.standard.data(forKey: checkpointKey)
            .flatMap { try? JSONDecoder().decode(PhoneCaptureCheckpoint.self, from: $0) }
        var asset: PHAsset?
        var accessIssue: PhoneCaptureError?
        do {
            asset = try await latestScreenshot()
        } catch PhoneCaptureError.noScreenshot {
            // A phone without screenshots can still collect from the clipboard.
        } catch let error as PhoneCaptureError {
            accessIssue = error
        }
        try Task.checkCancellation()
        let board = UIPasteboard.general
        let count = board.changeCount
        let sampledAt = Date()
        let decision = PhoneCaptureDecision.choose(
            now: triggeredAt, screenshotID: asset?.localIdentifier, screenshotDate: asset?.creationDate,
            clipboardCount: count, hasClipboard: board.hasStrings || board.hasURLs || board.hasImages ||
                board.types.contains { Self.isMovieType($0) || $0 == UTType.fileURL.identifier },
            previous: checkpoint, lastObservation: lastObservation
        )
        let result: Self
        switch decision {
        case .screenshot:
            guard let asset else { throw PhoneCaptureError.screenshotUnavailable }
            try await saveScreenshot(asset, in: store)
            result = .screenshot
        case .clipboard:
            guard try await saveClipboard(from: board, in: store) != nil else { throw PhoneCaptureError.saveFailed }
            result = .clipboard
        case .noChange:
            if let accessIssue { throw accessIssue }
            return nil
        }

        let handled = PhoneCaptureCheckpoint(date: sampledAt, clipboardCount: count,
                                             screenshotID: asset?.localIdentifier ?? checkpoint?.screenshotID)
        UserDefaults.standard.set(try JSONEncoder().encode(handled), forKey: checkpointKey)
        return result
    }

    @MainActor
    func save(to store: CaptureStore) async throws {
        try Task.checkCancellation()
        switch self {
        case .screenshot:
            let asset = try await Self.latestScreenshot()
            try await Self.saveScreenshot(asset, in: store)
        case .clipboard:
            guard try await Self.saveClipboard(from: .general, in: store) != nil else { throw PhoneCaptureError.saveFailed }
        }
    }

    @MainActor
    private static func saveScreenshot(_ asset: PHAsset, in store: CaptureStore) async throws {
        let data = try await imageData(for: asset)
        try Task.checkCancellation()
        let title = asset.creationDate.map { "截图 · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "截图"
        guard store.add(title, attachment: .image(data), origin: .phoneScreenshot) != nil else { throw PhoneCaptureError.saveFailed }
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
    static func saveClipboard(from pasteboard: UIPasteboard, in store: CaptureStore) async throws -> Capture? {
        // A copied movie can also offer a poster image or a caption.
        if let movieType = pasteboard.types.first(where: isMovieType),
           let provider = pasteboard.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(movieType) }) {
            let directory = store.localDirectory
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
            return store.add(file.lastPathComponent, attachment: .files([file]), origin: .phoneClipboard)
        }
        let fileURL = pasteboard.contains(pasteboardTypes: [UTType.fileURL.identifier])
            ? pasteboard.value(forPasteboardType: UTType.fileURL.identifier) as? URL : nil
        let url = fileURL ?? (pasteboard.hasURLs ? pasteboard.url : nil)
        if let url, url.isFileURL, [.video, .image].contains(AttachmentFileKind(url)) {
            let directory = store.localDirectory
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
            return store.add(file.lastPathComponent, attachment: .files([file]), origin: .phoneClipboard)
        }
        if pasteboard.hasImages {
            // Some apps also supply a caption or URL. Keep the actual image when one is available.
            for identifier in pasteboard.types where UTType(identifier)?.conforms(to: .image) == true {
                if let data = pasteboard.data(forPasteboardType: identifier),
                   let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
                    return store.add("剪贴板图片", attachment: .image(data), origin: .phoneClipboard)
                }
            }
            guard let data = pasteboard.image?.pngData() else { throw PhoneCaptureError.clipboardUnreadable }
            return store.add("剪贴板图片", attachment: .image(data), origin: .phoneClipboard)
        }
        let text = pasteboard.hasStrings ? pasteboard.string : nil
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return store.add(text, link: url, formattedBody: CaptureMarkdown.titleAndBody(text), origin: .phoneClipboard)
        }
        if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            return store.add(url.absoluteString, link: url, origin: .phoneClipboard)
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
    case clipboardEmpty, clipboardUnsupported, clipboardUnreadable, saveFailed

    var errorDescription: String? {
        switch self {
        case .busy: "上一条内容正在保存。"
        case .photosAccess: "请在 iPhone 设置中允许 Neven 访问照片，再保存截图。"
        case .noScreenshot: "相册里还没有截图。请先截屏并保存到照片。"
        case .noAccessibleScreenshot: "Neven 可访问的照片中没有截图。请把截图加入允许访问的照片，或授予完整访问权限。"
        case .screenshotUnavailable: "未能读取这张截图。如果原图在 iCloud，请检查网络后重试。"
        case .clipboardEmpty: "剪贴板是空的。请先复制文字、链接或图片。"
        case .clipboardUnsupported: "请复制文字、网页链接、图片或视频，再存入 Neven。"
        case .clipboardUnreadable: "未能读取剪贴板。请允许粘贴，再复制一次并重试。"
        case .saveFailed: "Neven 未能写入这条记录。请检查手机存储空间后重试。"
        }
    }
}
