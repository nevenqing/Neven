import AppKit
import CryptoKit
import UniformTypeIdentifiers
import ImageIO
import SwiftUI

extension Capture {
    func displayTitle(webpageTitle: String? = nil, linkFallbackTitle: String? = nil) -> String {
        if kind == .task { return taskDisplayTitle }
        if let noteTitle { return noteTitle }
        if category == .collection, link != nil, let webpageTitle { return webpageTitle }
        if let capturedNoteTitle { return capturedNoteTitle }
        if IdeaAudio(record: self) != nil { return "语音笔记" }
        return webpageTitle ?? linkFallbackTitle ?? link?.host ?? attachment?.title ?? category.label
    }
}

struct CollectionPreviewPane: View {
    let url: URL
    let webpageTitle: String?
    var sourceOnly = false
    var expandPreview: (() -> Void)? = nil
    var loadPreview: (() -> Void)? = nil
    let onEditLink: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            NevenActionIcon.link.image(18)
                .foregroundStyle(SuishouTheme.muted)
                .frame(width: 24)
                .accessibilityHidden(true)
            if sourceOnly {
                Text(CollectionLinkPlatform(url)?.name ?? url.host ?? "网页")
                    .font(.system(size: 12))
                    .foregroundStyle(SuishouTheme.muted)
                    .lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(webpageTitle ?? url.host ?? "网页")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(webpageTitle == nil ? url.absoluteString : (url.host ?? url.absoluteString))
                        .font(.system(size: 11))
                        .foregroundStyle(SuishouTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if let loadPreview {
                Button("预览网页", action: loadPreview)
                    .buttonStyle(.link)
                    .accessibilityIdentifier("publicPreviewOnce")
            } else if let expandPreview {
                Button(action: expandPreview) {
                    NevenActionIcon.expand.control(target: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(SuishouTheme.accent)
                .help("放大网页预览")
                .accessibilityLabel("放大网页预览")
                .accessibilityIdentifier("expandCollectionPreview")
            }
            if isPreviewURL(url) {
                CollectionOriginalLink(url: url)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, sourceOnly ? 1 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
        .help(url.absoluteString)
        .contextMenu {
            Button("更改链接…", action: onEditLink)
        }
        .accessibilityIdentifier("collectionPreviewPane")
    }
}

struct CollectionOriginalLink: View {
    let url: URL

    var body: some View {
        Link(destination: url) {
            NevenActionIcon.external.image(17).frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .foregroundStyle(SuishouTheme.accent)
        .help("打开原网页")
        .accessibilityLabel("打开原网页")
        .accessibilityIdentifier("openCollectionOriginal")
    }
}

/// Cards and the reader ask for the same URL. Keep a single in-flight request even when
/// scrolling removes a card, and write a complete snapshot before making it available.
actor CollectionPreviewCache {
    static let shared = CollectionPreviewCache()

    private let directory: URL
    private let fetch: @Sendable (URL) async -> SharePreview?
    private var inFlight: [URL: Task<SharePreview?, Never>] = [:]
    private var retryAfter: [URL: Date] = [:]

    init(directory: URL? = nil, fetch: @escaping @Sendable (URL) async -> SharePreview? = { await SharePreview.fetch($0) }) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/LinkPreviews", isDirectory: true)
        self.fetch = fetch
    }

    private func cacheFile(for url: URL) -> URL {
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key + ".json")
    }

    func searchFields(for urls: Set<URL>) -> [URL: [String]] {
        struct CachedText: Decodable {
            let url: URL
            let title: String?
            let summary: String?
            let source: String?
        }
        var result: [URL: [String]] = [:]
        let decoder = JSONDecoder()
        for url in urls {
            if Task.isCancelled { break }
            guard let data = try? Data(contentsOf: cacheFile(for: url), options: .mappedIfSafe),
                  let entry = try? decoder.decode(CachedText.self, from: data), entry.url == url else { continue }
            result[url] = [entry.title, entry.summary, entry.source].compactMap { $0 }
        }
        return result
    }

    func preview(for url: URL) async -> SharePreview? {
        if let running = inFlight[url] { return await running.value }
        let file = cacheFile(for: url)
        if let bytes = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(SharePreview.self, from: bytes),
           saved.url == url { return saved }
        #if BRACKET_PUBLIC_CN
        guard UserDefaults.standard.bool(forKey: PublicEdition.linkPreviewsKey) else { return nil }
        #endif
        if let until = retryAfter[url], until > Date() { return nil }

        let task = Task { await fetch(url) }
        inFlight[url] = task
        let preview = await task.value
        inFlight[url] = nil
        guard let preview, preview.url == url else {
            retryAfter[url] = Date().addingTimeInterval(90)
            return nil
        }
        retryAfter[url] = nil
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(preview).write(to: file, options: .atomic)
        } catch {
            // Keep the just-retrieved preview usable if storage is temporarily unavailable.
        }
        return preview
    }
}

struct CollectionLinkCardSummary: View {
    let url: URL
    let savedTitle: String?
    var cache: CollectionPreviewCache = .shared
    var showsPlaceholder = true
    @State private var result: SharePreview?

    var body: some View {
        let platform = CollectionLinkPlatform(url)
        let preview = result?.url == url ? result : nil
        let title = savedTitle ?? preview?.title ?? platform?.name ?? url.host ?? url.absoluteString
        Group {
            if preview != nil || showsPlaceholder {
                card(preview: preview, platform: platform, title: title)
            }
        }
        .task(id: url) {
            let loaded = await cache.preview(for: url)
            if !Task.isCancelled { result = loaded }
        }
    }

    private func card(preview: SharePreview?, platform: CollectionLinkPlatform?, title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let image = preview?.coverImage {
                Rectangle().fill(SuishouTheme.field)
                    .aspectRatio(2.15, contentMode: .fit)
                    .frame(maxHeight: 150)
                    .overlay { Image(nsImage: image).resizable().scaledToFill() }
                    .clipped()
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SuishouTheme.ink)
                    .lineSpacing(2)
                    .lineLimit(3)
                if let sourceTitle = preview?.title, sourceTitle != title {
                    Text(sourceTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(SuishouTheme.muted)
                        .lineLimit(2)
                }
                if let summary = preview?.summary, summary != title, summary != preview?.title {
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(SuishouTheme.muted)
                        .lineSpacing(2)
                        .lineLimit(2)
                }
                if let source = preview?.source ?? platform?.name ?? url.host, source != title {
                    Label { Text(source) } icon: { NevenActionIcon.named(platform?.symbol ?? "link", size: 15) }
                        .font(.system(size: 11))
                        .foregroundStyle(SuishouTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.top, 3)
                }
            }
            .padding(13)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}
