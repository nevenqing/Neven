import AppKit
import Combine
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum ClipboardKind: String, CaseIterable, Codable, Identifiable {
    case text, link, image, file

    var id: String { rawValue }

    var label: String {
        switch self {
        case .text: "文本"
        case .link: "链接"
        case .image: "图片"
        case .file: "文件"
        }
    }

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

struct ClipboardCollection: Codable, Identifiable, Equatable {
    enum LabelColor: String, Codable, CaseIterable {
        case pink, green, orange, blue, purple, neutral

        static func initial(_ index: Int) -> Self {
            let palette: [Self] = [.pink, .green, .orange, .blue, .purple]
            return palette[index % palette.count]
        }
    }
    fileprivate static let legacyInboxID = UUID(uuid: (0x72, 0x8D, 0xE6, 0xFF, 0x51, 0xF1, 0x4B, 0xB3,
                                                     0xB8, 0x05, 0xDA, 0xE0, 0x4F, 0x6D, 0x9A, 0x47))

    var id = UUID()
    var name: String
    var labelColor: LabelColor?

    var displayName: String {
        name == SuishouBrand.name ? name + "（自定义）" : name
    }
}

struct ClipboardEntry: Codable, Identifiable, Equatable {
    struct ImageInfo: Codable, Equatable {
        let pasteboardType: String
        let width: Int?
        let height: Int?
    }

    var id = UUID()
    let kind: ClipboardKind
    let text: String?
    var imageData: Data?
    let fileURLs: [URL]
    let createdAt: Date
    let sourceName: String?
    var collectionIDs: [UUID] = []
    var inboxCaptureID: UUID?
    var savedToInbox: Bool?
    var linkURL: URL?
    var imageInfo: ImageInfo?
    var rtfData: Data?
    var htmlData: Data?
    var sourceBundleID: String?
    var imageDigest: Data?
    var imageByteCount: Int?
    var displayAlias: String?

    var title: String {
        switch kind {
        case .text:
            return text?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? kind.label
        case .link:
            return (linkURL?.host ?? text).flatMap(\.nonEmpty) ?? kind.label
        case .image:
            return kind.label
        case .file:
            return fileURLs.first?.lastPathComponent.nonEmpty ?? kind.label
        }
    }

    var detail: String {
        switch kind {
        case .text:
            return "\(text?.count ?? 0) 个字符"
        case .link:
            return linkURL?.absoluteString ?? text ?? ""
        case .image:
            guard let width = imageInfo?.width, let height = imageInfo?.height else {
                return (imageByteCount ?? imageData?.count).map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? ""
            }
            return "\(width) × \(height)"
        case .file:
            return fileURLs.count == 1 ? (fileURLs.first?.deletingLastPathComponent().path ?? "") : "\(fileURLs.count) 个文件"
        }
    }

    var isInInbox: Bool { savedToInbox == true && inboxCaptureID != nil }

    fileprivate mutating func migrateInboxReceipt() {
        guard collectionIDs.contains(ClipboardCollection.legacyInboxID) else { return }
        collectionIDs.removeAll { $0 == ClipboardCollection.legacyInboxID }
        if inboxCaptureID != nil { savedToInbox = true }
    }

    var displaySourceName: String? {
        if let sourceBundleID, sourceBundleID == Bundle.main.bundleIdentifier { return SuishouBrand.name }
        return sourceName
    }

    fileprivate var imageFingerprint: Data? { imageDigest ?? imageData.map { Data(SHA256.hash(data: $0)) } }

    fileprivate func matchesPayload(of other: ClipboardEntry) -> Bool {
        kind == other.kind && text == other.text && imageFingerprint == other.imageFingerprint && fileURLs == other.fileURLs
            && linkURL == other.linkURL && rtfData == other.rtfData && htmlData == other.htmlData
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

@MainActor
final class ClipboardStore: ObservableObject {
    @Published private(set) var entries: [ClipboardEntry] = []
    @Published private(set) var collections: [ClipboardCollection] = []
    @Published private(set) var isRecording: Bool
    @Published private(set) var errorMessage: String?
    @Published private(set) var undoEntryCount = 0

    private struct Archive: Codable {
        var entries: [ClipboardEntry] = []
        var collections: [ClipboardCollection] = []
        var isRecording: Bool
        var removedEntries: [ClipboardEntry]?
        var weChatFolderBookmark: Data?

        private enum LegacyEntryKey: String, CodingKey { case isFavorite }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(collections, forKey: .collections)
            try container.encode(isRecording, forKey: .isRecording)
            try container.encodeIfPresent(removedEntries, forKey: .removedEntries)
            try container.encodeIfPresent(weChatFolderBookmark, forKey: .weChatFolderBookmark)
            var items = container.nestedUnkeyedContainer(forKey: .entries)
            for entry in entries {
                let item = items.superEncoder()
                try entry.encode(to: item)
                // Releases through 0.3.25 require this key to open the archive after a downgrade.
                var legacy = item.container(keyedBy: LegacyEntryKey.self)
                try legacy.encode(false, forKey: .isFavorite)
            }
        }
    }

    private static let maximumImageBytes = 256 * 1024 * 1024
    private static let maximumTextBytes = 1024 * 1024
    private static let maximumFormattingBytes = 256 * 1024
    private static let maximumFiles = 64
    private static let maximumCollections = 32
    private static let ignoredTypes: Set<String> = [
        "org.nspasteboard.concealedtype", "org.nspasteboard.transienttype", "org.nspasteboard.autogeneratedtype",
        "de.petermaurer.transientpasteboardtype", "com.agilebits.onepassword"
    ]
    private static let ignoredApplicationIDs: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword", "com.agilebits.onepassword4", "com.agilebits.onepassword7",
        "com.apple.passwords", "com.apple.keychainaccess", "com.bitwarden.desktop",
        "com.dashlane.dashlane", "com.enpass.enpass", "com.lastpass.lastpass", "org.keepassxc.keepassxc"
    ]
    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.gif.identifier), .init(UTType.heic.identifier)
    ]

    private let storageURL: URL
    private let weChatFiles: URL
    private var imagesDirectory: URL { storageURL.appendingPathExtension("images") }
    private lazy var pasteboard = NSPasteboard.general
    private let sourceApplication: () -> NSRunningApplication?
    private var archive: Archive
    private var canWrite = true
    private var started = false
    private var lastChangeCount: Int?
    private var pollingTask: Task<Void, Never>?

    init(
        storageURL: URL,
        pasteboard: NSPasteboard? = nil,
        weChatFiles: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"),
        recordByDefault: Bool = WorkspaceConfiguration.current.clipboardCaptureByDefault,
        sourceApplication: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    ) {
        self.storageURL = storageURL
        self.weChatFiles = weChatFiles
        self.sourceApplication = sourceApplication
        // The installation default applies only if no saved preference exists.
        self.archive = Archive(isRecording: recordByDefault)
        self.isRecording = recordByDefault
        if let pasteboard { self.pasteboard = pasteboard }
        load()
    }

    var currentChangeCount: Int { pasteboard.changeCount }

    func start() {
        started = true
        guard isRecording, pollingTask == nil else { return }
        lastChangeCount = pasteboard.changeCount
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(450)) }
                catch { break }
                guard let self else { break }
                self.checkForChanges()
            }
        }
    }

    func toggleRecording() {
        setRecording(!isRecording)
    }

    func setRecording(_ enabled: Bool) {
        guard enabled != isRecording else { return }
        var next = archive
        next.isRecording = enabled
        if enabled {
            guard commit(next) else { return }
            // Never pick up a copy made before consent, including while paused.
            if started { start() } else { lastChangeCount = pasteboard.changeCount }
        } else {
            // Stop even when the disk cannot persist the new preference.
            pollingTask?.cancel()
            pollingTask = nil
            lastChangeCount = nil
            isRecording = false
            if !commit(next) {
                archive.isRecording = false
                errorMessage = "本次已暂停记录，但未能保存设置。下次打开时请检查。"
            }
        }
    }

    func checkForChanges() {
        guard isRecording, canWrite else { return }
        let changeCount = pasteboard.changeCount
        guard let previous = lastChangeCount else {
            lastChangeCount = changeCount
            return
        }
        guard changeCount != previous else { return }
        lastChangeCount = changeCount
        let source = sourceApplication()
        let sourceID = source?.bundleIdentifier?.lowercased()
        guard sourceID.map({ !Self.ignoredApplicationIDs.contains($0) }) ?? true else { return }
        guard let items = pasteboard.pasteboardItems, !items.isEmpty,
              !items.contains(where: hasIgnoredType) else { return }
        guard var entry = readEntry(items, sourceName: source?.localizedName), pasteboard.changeCount == changeCount else {
            return
        }
        entry.sourceBundleID = source?.bundleIdentifier
        register(entry)
    }

    // A file URL on the clipboard is not proof that the editor can read an image.
    // Never replace it or dismiss the shelf until we have actual image data.
    func preparePaste(_ entry: ClipboardEntry) -> Int? {
        restore(entry) ? lastChangeCount : nil
    }

    func weChatExport(for id: UUID) -> URL? {
        guard let entry = entries.first(where: { $0.id == id }), entry.kind == .file else { return nil }
        return weChatImage(entry.fileURLs)
    }

    var hasWeChatFolder: Bool { archive.weChatFolderBookmark != nil }

    func forgetWeChatFolder() {
        var next = archive
        next.weChatFolderBookmark = nil
        _ = commit(next)
    }

    func weChatFolder(for id: UUID) -> URL? {
        weChatExport(for: id).map(exportRoot)
    }

    private func exportRoot(_ file: URL) -> URL {
        let depth = file.pathComponents.count - weChatFiles.standardizedFileURL.pathComponents.count
        return (3..<depth).reduce(file) { url, _ in url.deletingLastPathComponent() }
    }

    // The user can select only the RWTemp directory of this particular copied file.
    // No directory listing, account discovery or background import.
    func authorizeWeChatFolder(_ folder: URL, for id: UUID) -> Bool {
        guard isRecording, canWrite, folder.isFileURL,
              folder.standardizedFileURL.path == weChatFolder(for: id)?.path else { return false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let bookmark = (try? folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                       includingResourceValuesForKeys: nil, relativeTo: nil))
                ?? (try? folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil))
        else { return false }
        var next = archive
        next.weChatFolderBookmark = bookmark
        return commit(next)
    }

    private func authorizedFolder(for file: URL) -> URL? {
        guard let data = archive.weChatFolderBookmark else { return nil }
        var stale = false
        let options: [URL.BookmarkResolutionOptions] = [
            [.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting]
        ]
        for flags in options {
            if let folder = try? URL(resolvingBookmarkData: data, options: flags, relativeTo: nil,
                                     bookmarkDataIsStale: &stale),
               folder.isFileURL, folder.standardizedFileURL.path == exportRoot(file).path {
                return folder
            }
        }
        return nil
    }

    func copyAuthorizedImage(_ file: URL, for id: UUID) -> Bool {
        guard let entry = entries.first(where: { $0.id == id }),
              let expected = weChatExport(for: id), weChatImage([file]) == expected else { return false }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return restore(entry)
    }

    private func cacheRecoveredImage(_ data: Data, info: ClipboardEntry.ImageInfo?, for old: ClipboardEntry) {
        guard isRecording, canWrite, let index = archive.entries.firstIndex(where: { $0.id == old.id }),
              archive.entries[index].kind == .file else { return }
        let id = old.id
        var saved = ClipboardEntry(id: id, kind: .image, text: nil, imageData: data, fileURLs: [],
            createdAt: old.createdAt, sourceName: old.sourceName, collectionIDs: old.collectionIDs,
            inboxCaptureID: old.inboxCaptureID, savedToInbox: old.savedToInbox,
            imageInfo: info, sourceBundleID: old.sourceBundleID)
        do { try storeImage(for: &saved) } catch {
            errorMessage = "图片已读取，未能保存本机副本。"
            return
        }
        var next = archive
        next.entries[index] = saved
        if !commit(next) { removeImage(for: saved) }
    }

    @discardableResult
    func restore(_ entry: ClipboardEntry) -> Bool {
        let objects: [any NSPasteboardWriting]
        switch entry.kind {
        case .file:
            if let file = weChatImage(entry.fileURLs) {
                // Older history rows only contain the export URL. A file promise or URL
                // alone doesn't give a chat editor a clipboard image.
                guard let image = readExport(file),
                      let value = imageEntry(image.data, type: image.type, sourceName: entry.sourceName),
                      let item = imageItem(image.data, type: image.type) else {
                    errorMessage = hasWeChatFolder ? "微信原图已失效或授权不可用，请重新复制或授权。" : "微信原图无法读取。请授权临时图片文件夹，或选择原图。"
                    return false
                }
                cacheRecoveredImage(image.data, info: value.imageInfo, for: entry)
                objects = [item]
            } else {
                objects = entry.fileURLs.filter(\.isFileURL).map { $0 as NSURL }
            }
        case .text, .link, .image:
            let item: NSPasteboardItem
            if entry.kind == .image {
                guard let data = imageData(for: entry), let info = entry.imageInfo,
                      let image = imageItem(data, type: .init(info.pasteboardType)) else {
                    errorMessage = "无法读取这条剪贴板图片。"
                    return false
                }
                item = image
            } else { item = NSPasteboardItem() }
            if let text = entry.text ?? entry.linkURL?.absoluteString { item.setString(text, forType: .string) }
            if let url = entry.linkURL { item.setString(url.absoluteString, forType: .URL) }
            if let rtf = entry.rtfData { item.setData(rtf, forType: .rtf) }
            if let html = entry.htmlData { item.setData(html, forType: .html) }
            objects = item.types.isEmpty ? [] : [item]
        }

        guard !objects.isEmpty else {
            errorMessage = "这条记录没有可复制的内容。"
            return false
        }
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(objects)
        lastChangeCount = pasteboard.changeCount
        if !written { errorMessage = "复制到系统剪贴板失败。" }
        return written
    }

    func delete(_ id: UUID) {
        deleteEntries([id])
    }

    @discardableResult
    func deleteEntries(_ ids: Set<UUID>) -> Bool {
        removeEntries(archive.entries.filter { ids.contains($0.id) })
    }

    func clearHistory() {
        removeEntries(archive.entries.filter { $0.collectionIDs.isEmpty })
    }

    var hasUngroupedHistory: Bool {
        entries.contains { $0.collectionIDs.isEmpty } ||
        archive.removedEntries?.contains { $0.collectionIDs.isEmpty } == true
    }

    // Permanently clear ungrouped history, including its undo copies. Keep
    // grouped clips and never delete the files users originally copied.
    func eraseLocalHistory() async {
        guard hasUngroupedHistory else { return }
        let files = (archive.entries + (archive.removedEntries ?? []))
            .filter { $0.collectionIDs.isEmpty && $0.kind == .image }.map(imageURL(for:))
        var next = archive
        next.entries.removeAll { $0.collectionIDs.isEmpty }
        next.removedEntries?.removeAll { $0.collectionIDs.isEmpty }
        if next.removedEntries?.isEmpty == true { next.removedEntries = nil }
        guard commit(next) else { return }
        if isRecording { lastChangeCount = pasteboard.changeCount }
        let removed = await Task.detached(priority: .utility) {
            var success = true
            for file in files {
                do { try FileManager.default.removeItem(at: file) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
                catch { success = false }
            }
            return success
        }.value
        if !removed { errorMessage = "历史记录已清空，部分本机图片副本未能移除。" }
    }

    @discardableResult
    private func removeEntries(_ entries: [ClipboardEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        let previousRemoval = archive.removedEntries ?? []
        let ids = Set(entries.map(\.id))
        var next = archive
        next.entries.removeAll { ids.contains($0.id) }
        next.removedEntries = entries
        guard commit(next) else { return false }
        previousRemoval.forEach(removeImage(for:))
        return true
    }

    @discardableResult
    func undoLastDeletion() -> Bool {
        guard let removed = archive.removedEntries, !removed.isEmpty else { return false }
        let groupIDs = Set(archive.collections.map(\.id))
        var next = archive
        var discardedCopies: [ClipboardEntry] = []
        for var entry in removed {
            entry.collectionIDs.removeAll { !groupIDs.contains($0) }
            if let index = next.entries.firstIndex(where: { $0.matchesPayload(of: entry) }) {
                var copy = next.entries[index]
                if copy.displayAlias == nil { copy.displayAlias = entry.displayAlias }
                let additionalGroups = entry.collectionIDs.filter { !copy.collectionIDs.contains($0) }
                copy.collectionIDs += additionalGroups
                if copy.inboxCaptureID == nil || (!copy.isInInbox && entry.isInInbox) {
                    copy.inboxCaptureID = entry.inboxCaptureID
                    copy.savedToInbox = entry.savedToInbox
                }
                next.entries[index] = copy
                if copy.id != entry.id { discardedCopies.append(entry) }
            } else {
                next.entries.append(entry)
            }
        }
        next.entries.sort { $0.createdAt > $1.createdAt }
        next.removedEntries = nil
        guard commit(next) else { return false }
        discardedCopies.forEach(removeImage(for:))
        return true
    }

    @discardableResult
    func createCollection(_ name: String) -> ClipboardCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else {
            errorMessage = "分组名称需要 1 到 40 个字符。"
            return nil
        }
        if let existing = collections.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        guard collections.count < Self.maximumCollections else {
            errorMessage = "已达到分组数量上限。"
            return nil
        }
        var next = archive
        let collection = ClipboardCollection(name: trimmed, labelColor: .initial(collections.count))
        next.collections.append(collection)
        return commit(next) ? collection : nil
    }

    func renameEntry(_ id: UUID, to name: String) -> Bool {
        guard let index = archive.entries.firstIndex(where: { $0.id == id }) else { return false }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 40 else {
            errorMessage = "名称不能超过 40 个字符。"
            return false
        }
        var next = archive
        next.entries[index].displayAlias = value.isEmpty ? nil : value
        return commit(next)
    }

    func renameCollection(_ id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = archive.collections.firstIndex(where: { $0.id == id }) else { return false }
        guard !trimmed.isEmpty, trimmed.count <= 40 else {
            errorMessage = "分组名称需要 1 到 40 个字符。"
            return false
        }
        guard !collections.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else {
            errorMessage = "已有同名分组，请换一个名称。"
            return false
        }
        var next = archive
        next.collections[index].name = trimmed
        return commit(next)
    }

    func setCollectionColor(_ id: UUID, to color: ClipboardCollection.LabelColor) {
        guard let index = archive.collections.firstIndex(where: { $0.id == id }) else { return }
        var next = archive
        next.collections[index].labelColor = color
        commit(next)
    }

    // Dropping is additive, even when a clip already belongs to the destination.
    @discardableResult
    func addToCollection(_ collectionID: UUID, for entryID: UUID) -> Bool {
        updateCollection(collectionID, for: entryID, toggle: false)
    }

    func toggleCollection(_ collectionID: UUID, for entryID: UUID) {
        _ = updateCollection(collectionID, for: entryID, toggle: true)
    }

    private func updateCollection(_ collectionID: UUID, for entryID: UUID, toggle: Bool) -> Bool {
        guard collections.contains(where: { $0.id == collectionID }),
              let index = archive.entries.firstIndex(where: { $0.id == entryID }) else { return false }
        let membership = archive.entries[index].collectionIDs.firstIndex(of: collectionID)
        if !toggle && membership != nil { return true }
        var next = archive
        if let membership {
            next.entries[index].collectionIDs.remove(at: membership)
        } else {
            next.entries[index].collectionIDs.append(collectionID)
        }
        return commit(next)
    }

    // Reserving the record ID makes the two-file save safe to retry.
    func reserveInboxCapture(for id: UUID, replacing: Bool, reusing existingID: UUID? = nil) -> UUID? {
        guard let index = archive.entries.firstIndex(where: { $0.id == id }) else { return nil }
        if !replacing, let previousID = archive.entries[index].inboxCaptureID { return previousID }
        let captureID = existingID ?? UUID()
        var next = archive
        next.entries[index].inboxCaptureID = captureID
        next.entries[index].savedToInbox = nil
        return commit(next) ? captureID : nil
    }

    func markInInbox(_ id: UUID) -> Bool {
        guard let index = archive.entries.firstIndex(where: { $0.id == id }) else { return false }
        guard archive.entries[index].inboxCaptureID != nil else { return false }
        if archive.entries[index].isInInbox { return true }
        var next = archive
        next.entries[index].savedToInbox = true
        return commit(next)
    }

    func deleteCollection(_ id: UUID) {
        guard collections.contains(where: { $0.id == id }) else { return }
        var next = archive
        next.collections.removeAll { $0.id == id }
        for index in next.entries.indices {
            next.entries[index].collectionIDs.removeAll { $0 == id }
        }
        commit(next)
    }

    func clearError() { errorMessage = nil }

    @discardableResult
    func register(_ entry: ClipboardEntry) -> Bool {
        guard isRecording, canWrite, !Self.containsCredential(entry) else { return false }
        var updated = entry
        var next = archive
        if let imageData = updated.imageData {
            updated.imageDigest = Data(SHA256.hash(data: imageData))
        }
        let isNewEntry: Bool
        if let duplicate = next.entries.firstIndex(where: { $0.matchesPayload(of: updated) }) {
            let saved = next.entries.remove(at: duplicate)
            updated.id = saved.id
            updated.displayAlias = saved.displayAlias
            updated.collectionIDs = saved.collectionIDs
            updated.inboxCaptureID = saved.inboxCaptureID
            updated.savedToInbox = saved.savedToInbox
            isNewEntry = false
        } else {
            if next.entries.contains(where: { $0.id == updated.id }) ||
                next.removedEntries?.contains(where: { $0.id == updated.id }) == true {
                updated.id = UUID()
                updated.inboxCaptureID = nil
                updated.savedToInbox = nil
            }
            isNewEntry = true
        }
        do {
            try storeImage(for: &updated)
        } catch {
            errorMessage = "无法保存本机剪贴板图片。"
            return false
        }
        next.entries.insert(updated, at: 0)
        let saved = commit(next)
        if !saved && isNewEntry { removeImage(for: updated) }
        return saved
    }

    func imageData(for entry: ClipboardEntry) -> Data? {
        Self.readImage(entry, at: imageURL(for: entry))
    }

    func imageThumbnail(for entry: ClipboardEntry, maxPixels: Int) async -> NSImage? {
        let file = imageURL(for: entry)
        let read = Task.detached(priority: .utility) {
            Task.isCancelled ? nil : Self.readImage(entry, at: file)
        }
        let data = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard !Task.isCancelled, let data else { return nil }
        return await ClipboardPreview.imageThumbnail(data, maxPixels: maxPixels)
    }

    nonisolated private static func readImage(_ entry: ClipboardEntry, at file: URL) -> Data? {
        guard entry.kind == .image,
              let data = entry.imageData ?? (try? Data(contentsOf: file, options: .mappedIfSafe)),
              !data.isEmpty else { return nil }
        if let count = entry.imageByteCount, count != data.count { return nil }
        if let digest = entry.imageDigest, digest != Data(SHA256.hash(data: data)) { return nil }
        return data
    }

    private func imageURL(for entry: ClipboardEntry) -> URL {
        imagesDirectory.appendingPathComponent(entry.id.uuidString, isDirectory: false)
    }

    private func storeImage(for entry: inout ClipboardEntry) throws {
        guard let data = entry.imageData else { return }
        try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: imageURL(for: entry), options: .atomic)
        entry.imageDigest = entry.imageFingerprint
        entry.imageByteCount = data.count
        entry.imageData = nil
    }

    private func removeImage(for entry: ClipboardEntry) {
        guard entry.kind == .image else { return }
        try? FileManager.default.removeItem(at: imageURL(for: entry))
    }

    private func hasIgnoredType(_ item: NSPasteboardItem) -> Bool {
        item.types.contains { Self.ignoredTypes.contains($0.rawValue.lowercased()) }
    }

    // Inspect only the representations we would persist. A web page can put an
    // innocuous label in plain text and the actual token in a link or rich text.
    private static let credential = try! NSRegularExpression(
        pattern: #"(?i)(?<![a-z0-9])(?:sk-[a-z0-9_-]{16,}|bearer[ \t]+[a-z0-9._~+/-]{12,}|(?:authorization|(?:x[-_])?api[-_]?key)["']?\s*[:=]\s*["']?(?:basic[ \t]+)?[a-z0-9._~+/-]{12,})"#
    )

    private static func containsCredential(_ entry: ClipboardEntry) -> Bool {
        func matches(_ text: String) -> Bool {
            let range = NSRange(text.startIndex..., in: text)
            return credential.firstMatch(in: text, range: range) != nil
        }
        func sensitive(_ text: String) -> Bool {
            matches(text) || (text.contains("%") && text.removingPercentEncoding.map(matches) == true)
        }
        if let text = entry.text, sensitive(text) { return true }
        if let url = entry.linkURL, sensitive(url.absoluteString) { return true }
        if let html = entry.htmlData {
            // No HTML renderer here. Importing untrusted HTML could fetch remote resources.
            let markup = String(decoding: html, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
            if sensitive(markup) || sensitive(markup.replacingOccurrences(of: #"<[^<>]*>"#, with: "", options: .regularExpression)) {
                return true
            }
        }
        if let rtf = entry.rtfData {
            if matches(String(decoding: rtf, as: UTF8.self)) { return true }
            if let visible = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string, sensitive(visible) { return true }
        }
        return false
    }

    // Do not turn arbitrary copied files, folders or multi-file selections into images.
    private func weChatImage(_ files: [URL]) -> URL? {
        guard files.count == 1, let file = files.first, file.isFileURL,
              file.host.map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()) else { return nil }
        let parts = file.standardizedFileURL.pathComponents
        let root = weChatFiles.standardizedFileURL.pathComponents
        // Both RWTemp/<month>/<image> and RWTemp/<month>/<id>/<image> occur.
        guard parts.starts(with: root), (5...6).contains(parts.count - root.count),
              parts[root.count + 1] == "temp", parts[root.count + 2] == "RWTemp",
              parts[root.count + 3].range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
        else { return nil }
        return URL(fileURLWithPath: file.standardizedFileURL.path, isDirectory: false)
    }

    private func readExport(_ file: URL) -> (data: Data, type: NSPasteboard.PasteboardType)? {
        let folder = authorizedFolder(for: file)
        let scoped = folder?.startAccessingSecurityScopedResource() == true
        defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
        guard file.resolvingSymlinksInPath().path == file.path,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .volumeIsLocalKey]),
              info.isRegularFile == true, info.volumeIsLocal == true,
              let size = info.fileSize, (1...Self.maximumImageBytes).contains(size),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count == size,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let uti = CGImageSourceGetType(source) as String?,
              uti == UTType.png.identifier || uti == UTType.jpeg.identifier else { return nil }
        return (data, .init(uti))
    }

    private func imageEntry(_ data: Data, type: NSPasteboard.PasteboardType, sourceName: String?) -> ClipboardEntry? {
        guard data.count <= Self.maximumImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
        return ClipboardEntry(kind: .image, text: nil, imageData: data, fileURLs: [], createdAt: Date(),
            sourceName: sourceName, imageInfo: .init(pasteboardType: type.rawValue, width: width, height: height))
    }

    private func imageItem(_ data: Data, type: NSPasteboard.PasteboardType) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        guard Self.imageTypes.contains(type), item.setData(data, forType: type) else { return nil }
        // Expose PNG to web-based editors while retaining the original representation.
        if type == .tiff || type.rawValue == UTType.jpeg.identifier || type.rawValue == UTType.heic.identifier,
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
           let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0, width <= 8_000_000 / height,
           let bitmap = NSBitmapImageRep(data: data),
           let png = bitmap.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        return item
    }

    private func fileURLs(_ items: [NSPasteboardItem]) -> [URL] {
        items.compactMap { item in
            item.string(forType: .fileURL).flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
        }
    }

    private func readEntry(_ items: [NSPasteboardItem], sourceName: String?) -> ClipboardEntry? {
        let files = fileURLs(items)
        if let file = weChatImage(files) {
            // Prefer lossless inline data, then the actual export. Snapshot now:
            // WeChat can unlink RWTemp before the user picks this history entry.
            if let data = items.first(where: { $0.types.contains(.png) })?.data(forType: .png),
               let entry = imageEntry(data, type: .png, sourceName: sourceName) { return entry }
            // Ask AppKit for the original NSURL with its system-granted access.
            // A URL built from the file string alone does not carry that access.
            if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               weChatImage(urls) == file, let original = urls.first {
                let scoped = original.startAccessingSecurityScopedResource()
                defer { if scoped { original.stopAccessingSecurityScopedResource() } }
                if let image = readExport(file),
                   let entry = imageEntry(image.data, type: image.type, sourceName: sourceName) { return entry }
            } else if let image = readExport(file),
                      let entry = imageEntry(image.data, type: image.type, sourceName: sourceName) {
                return entry
            }
            for item in items {
                for type in Self.imageTypes where type != .png && item.types.contains(type) {
                    if let data = item.data(forType: type),
                       let entry = imageEntry(data, type: type, sourceName: sourceName) { return entry }
                }
            }
        }
        if !files.isEmpty {
            guard files.count <= Self.maximumFiles else {
                errorMessage = "这次复制了超过 \(Self.maximumFiles) 个文件，未收录。请分批复制。"
                return nil
            }
            return ClipboardEntry(kind: .file, text: nil, imageData: nil, fileURLs: files, createdAt: Date(), sourceName: sourceName)
        }
        if let item = items.first(where: { record in
            Self.imageTypes.contains(where: record.types.contains)
        }) {
            var exceedsLimit = false
            for type in Self.imageTypes where item.types.contains(type) {
                guard let data = item.data(forType: type) else { continue }
                guard data.count <= Self.maximumImageBytes else { exceedsLimit = true; continue }
                if let entry = imageEntry(data, type: type, sourceName: sourceName) { return entry }
            }
            errorMessage = exceedsLimit ? "剪贴板图片超过 256 MB，未收录。可通过「添加附件」保存原文件。"
                                        : "无法读取这张剪贴板图片，未收录。请重新复制原图。"
            return nil
        }

        guard let item = items.first(where: { $0.types.contains(.string) || $0.types.contains(.URL) }) else { return nil }
        let rawText = item.string(forType: .string)
        let address = webURL(item.string(forType: .URL)) ?? webURL(rawText)
        guard let text = rawText?.nonEmpty ?? address?.absoluteString else { return nil }
        guard text.utf8.count <= Self.maximumTextBytes else {
            errorMessage = "这段剪贴板文字超过 1 MB，未收录。请分段复制或以文件保存。"
            return nil
        }
        return ClipboardEntry(
            kind: address == nil ? .text : .link, text: text, imageData: nil, fileURLs: [], createdAt: Date(), sourceName: sourceName,
            linkURL: address, rtfData: formatting(item, .rtf), htmlData: formatting(item, .html)
        )
    }

    private func webURL(_ value: String?) -> URL? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    private func formatting(_ item: NSPasteboardItem, _ type: NSPasteboard.PasteboardType) -> Data? {
        guard item.types.contains(type), let data = item.data(forType: type), data.count <= Self.maximumFormattingBytes else { return nil }
        return data
    }

    private func load() {
        do {
            let data = try Data(contentsOf: storageURL)
            var decoded = try JSONDecoder().decode(Archive.self, from: data)
            // Older archives encoded a successful save as membership of a reserved group.
            decoded.collections.removeAll { $0.id == ClipboardCollection.legacyInboxID }
            for index in decoded.collections.indices where decoded.collections[index].labelColor == nil {
                decoded.collections[index].labelColor = .initial(index)
            }
            for index in decoded.entries.indices { decoded.entries[index].migrateInboxReceipt() }
            if var removed = decoded.removedEntries {
                for index in removed.indices { removed[index].migrateInboxReceipt() }
                decoded.removedEntries = removed
            }
            publish(decoded)
            let inlineImages = decoded.entries.indices.filter { decoded.entries[$0].imageData != nil }
            if !inlineImages.isEmpty {
                var migrated = decoded
                do {
                    for index in inlineImages { try storeImage(for: &migrated.entries[index]) }
                    commit(migrated)
                } catch {
                    errorMessage = "无法整理剪贴板图片，已有历史仍可使用。"
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            canWrite = false
            isRecording = false
            errorMessage = "无法读取剪贴板历史，原有文件已保留。"
        }
    }

    @discardableResult
    private func commit(_ next: Archive) -> Bool {
        guard canWrite else {
            errorMessage = "历史文件无法读取，请重新打开后再试。"
            return false
        }
        do {
            let folder = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(next)
            try data.write(to: storageURL, options: .atomic)
            publish(next)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "无法保存本机剪贴板历史。"
            return false
        }
    }

    private func publish(_ current: Archive) {
        archive = current
        entries = current.entries
        collections = current.collections
        isRecording = current.isRecording
        undoEntryCount = current.removedEntries?.count ?? 0
    }
}
