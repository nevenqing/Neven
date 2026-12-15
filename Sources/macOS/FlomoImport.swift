import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum FlomoImport {
    private static var isImporting = false

    static func present(for store: CaptureStore) {
        guard !isImporting else { return }
        isImporting = true

        let panel = NSOpenPanel()
        panel.title = "导入 flomo 记录"
        panel.message = "选择 flomo 导出的 ZIP、解压后的文件夹、笔记 HTML 或迁移清单 JSON。"
        panel.prompt = "预览"
        panel.allowedContentTypes = [.zip, .html, .json, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let sourceURL = panel.url else {
                isImporting = false
                return
            }
            Task { await importExport(at: sourceURL, into: store) }
        }
    }

    private static func importExport(at sourceURL: URL, into store: CaptureStore) async {
        defer { isImporting = false }
        let hasScopedAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasScopedAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        do {
            let source = try await Task.detached(priority: .userInitiated) { try readExport(at: sourceURL) }.value
            defer { if let temporary = source.temporaryDirectory { try? FileManager.default.removeItem(at: temporary) } }
            let knownIDs = store.processedIDs
            let fresh = source.notes.filter { !knownIDs.contains($0.id) }
            let skipped = source.notes.count - fresh.count
            let missing = fresh.filter { !$0.missingFiles.isEmpty }
            let complete = fresh.filter { $0.missingFiles.isEmpty }

            let alert = NSAlert()
            alert.messageText = "预览 flomo 导入"
            var lines = ["共 \(source.notes.count) 条笔记，可导入 \(complete.count) 条，已存在或已删除 \(skipped) 条。"]
            let availableFiles = complete.reduce(0) { $0 + $1.files.count }
            lines.append("随笔记导入 \(availableFiles) 个附件。")
            let count = missing.reduce(0) { $0 + $1.missingFiles.count }
            if count > 0 {
                lines.append("\(missing.count) 条笔记缺少 \(count) 个附件，将暂时跳过。补齐后可再次导入。")
                lines.append(contentsOf: missing.lazy.flatMap { note in
                    note.missingFiles.map { "第 \(note.ordinal) 条 · \(String($0.suffix(80)))" }
                }.prefix(3))
            }
            alert.informativeText = lines.joined(separator: "\n")
            guard !complete.isEmpty else {
                alert.addButton(withTitle: "好")
                alert.runModal()
                return
            }
            alert.addButton(withTitle: "导入 \(complete.count) 条")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let currentIDs = store.processedIDs
            let newNotes = complete.filter { !currentIDs.contains($0.id) }
            let imports = store.localDirectory.appendingPathComponent("Imports/Flomo", isDirectory: true)
            let batch = try await Task.detached(priority: .userInitiated) { try prepareBatch(newNotes, in: imports) }.value
            guard let inserted = store.importRecords(batch.records) else {
                if let directory = batch.directory { try? FileManager.default.removeItem(at: directory) }
                throw ImportFailure.saveFailed
            }
            if let directory = batch.directory {
                // Cloud sync may have inserted or deleted a duplicate while attachments were prepared.
                if inserted != batch.records.count {
                    let savedFiles = Dictionary(uniqueKeysWithValues: store.records.map { ($0.id, $0.attachment) })
                    for record in batch.records where savedFiles[record.id] != record.attachment {
                        try? FileManager.default.removeItem(at: directory.appendingPathComponent(record.id.uuidString))
                    }
                }
                if (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
            let duplicateCount = source.notes.count - missing.count - inserted
            showResult("导入完成", message: "已导入 \(inserted) 条，跳过重复或已删除 \(duplicateCount) 条，附件待补齐 \(missing.count) 条。")
        } catch {
            let message = (error as? ImportFailure)?.message ?? error.localizedDescription
            showResult("导入失败", message: message, warning: true)
        }
    }

    private static func showResult(_ title: String, message: String, warning: Bool = false) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = warning ? .warning : .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private struct Manifest: Decodable {
        struct Note: Decodable {
            let id: UUID
            let text: String
            let createdAt: String
            let link: String?
            let attachments: [String]
        }

        let version: Int
        let source: String
        let notes: [Note]
    }

    struct PreparedNote: Sendable {
        let ordinal: Int
        let id: UUID
        let text: String
        let date: Date
        let link: URL?
        let files: [URL]
        let missingFiles: [String]
    }

    struct Export: Sendable {
        let notes: [PreparedNote]
        let temporaryDirectory: URL?
    }

    private struct Batch: Sendable {
        let records: [Capture]
        let directory: URL?
    }

    private enum ImportFailure: Error {
        case invalidManifest, unsupportedVersion, invalidNote(Int), missingHTML, ambiguousHTML, invalidHTML, copyFile(Int), saveFailed

        var message: String {
            switch self {
            case .invalidManifest: "此文件不是有效的 flomo 迁移清单。"
            case .unsupportedVersion: "此迁移清单的来源或版本不受支持。"
            case .invalidNote(let index): "第 \(index) 条记录的内容、时间或链接无效。本次没有导入记录。"
            case .missingHTML: "文件夹内没有找到 flomo 导出的笔记 HTML。"
            case .ambiguousHTML: "文件夹内有多个 HTML，请直接选择要导入的笔记 HTML。"
            case .invalidHTML: "无法识别此文件中的 flomo 笔记。"
            case .copyFile(let note): "无法保存第 \(note) 条记录的附件。本次没有导入记录。"
            case .saveFailed: "无法保存本次导入。原有记录未更改。"
            }
        }
    }

    nonisolated static func readExport(at url: URL) throws -> Export {
        let manager = FileManager.default
        var temporary: URL?
        do {
            let source: URL
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                source = try findHTML(in: url)
            } else if url.pathExtension.lowercased() == "zip" {
                let folder = manager.temporaryDirectory.appendingPathComponent("suishou-flomo-" + UUID().uuidString)
                try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                temporary = folder
                try FlomoArchiveReader.unpack(url, into: folder)
                source = try findHTML(in: folder)
            } else {
                source = url
            }
            let notes = try source.pathExtension.lowercased() == "json" ? readManifest(at: source) : readHTML(at: source)
            return Export(notes: notes, temporaryDirectory: temporary)
        } catch {
            if let temporary { try? manager.removeItem(at: temporary) }
            throw error
        }
    }

    private nonisolated static func findHTML(in directory: URL) throws -> URL {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw ImportFailure.missingHTML }
        var html: URL?
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                if entries.level > 5 || ["files", "file", "__macosx"].contains(url.lastPathComponent.lowercased()) {
                    entries.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  ["html", "htm"].contains(url.pathExtension.lowercased()) else { continue }
            guard html == nil else { throw ImportFailure.ambiguousHTML }
            html = url
        }
        guard let html else { throw ImportFailure.missingHTML }
        return html
    }

    private nonisolated static func readHTML(at url: URL) throws -> [PreparedNote] {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 128 * 1024 * 1024 else { throw ImportFailure.invalidHTML }
        let html = try String(contentsOf: url, encoding: .utf8)
        let document = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let hasClass: (String) -> String = { "contains(concat(' ', normalize-space(@class), ' '), ' " + $0 + " ')" }
        let elements = try document.nodes(forXPath: "//*[" + hasClass("memo") + "]")
        guard !elements.isEmpty else { throw ImportFailure.invalidHTML }
        let base = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let iso = ISO8601DateFormatter()
        var occurrences: [UUID: Int] = [:]

        return try elements.enumerated().map { offset, node in
            let ordinal = offset + 1
            guard let element = node as? XMLElement,
                  let clock = try node.nodes(forXPath: ".//*[" + hasClass("time") + "]").first,
                  let time = clock.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let date = formatter.date(from: time) ?? iso.date(from: time),
                  let content = try node.nodes(forXPath: ".//*[" + hasClass("content") + "]").first else {
                throw ImportFailure.invalidNote(ordinal)
            }
            let text = htmlText(content).trimmingCharacters(in: .whitespacesAndNewlines)
            let hrefs = try content.nodes(forXPath: ".//a/@href").compactMap(\.stringValue)
            let link = hrefs.lazy.compactMap(validExternalLink).first ?? CaptureClassifier.foundLink(in: text).flatMap { validExternalLink($0.absoluteString) }
            let media = try node.nodes(forXPath: ".//img | .//audio | .//video | .//source | .//*[" + hasClass("files") + "]//a")
            var seen = Set<String>()
            var paths: [String] = []
            var files: [URL] = []
            var missing: [String] = []
            for case let item as XMLElement in media {
                guard let raw = ["src", "data-src", "href"].compactMap({ item.attribute(forName: $0)?.stringValue }).first,
                      !raw.isEmpty else { continue }
                var relative = raw.removingPercentEncoding ?? raw
                while relative.hasPrefix("./") { relative.removeFirst(2) }
                guard seen.insert(relative).inserted else { continue }
                paths.append(relative)
                let first = relative.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
                if ["file", "files"].contains(first), let file = localAttachment(relative, under: base.appendingPathComponent(first)) {
                    files.append(file)
                } else {
                    missing.append(relative)
                }
            }
            guard !text.isEmpty || !paths.isEmpty else { throw ImportFailure.invalidNote(ordinal) }
            // A native slug survives edits. Older exports carry just a local timestamp and content.
            let sourceID = ["data-slug", "data-id", "id"].compactMap { element.attribute(forName: $0)?.stringValue }
                .first(where: { !$0.isEmpty })
            let identity = sourceID.map { ["slug", $0] } ?? (["memo", time, text] + paths)
            let baseID = stableID(identity)
            let occurrence = occurrences[baseID, default: 0]
            occurrences[baseID] = occurrence + 1
            let id = occurrence == 0 ? baseID : stableID(identity + [String(occurrence)])
            return PreparedNote(ordinal: ordinal, id: id, text: text, date: date, link: link, files: files, missingFiles: missing)
        }
    }

    private nonisolated static func htmlText(_ node: XMLNode) -> String {
        if node.kind == .text { return node.stringValue ?? "" }
        let name = node.name?.lowercased()
        if name == "br" { return "\n" }
        if ["script", "style"].contains(name) { return "" }
        var value = (node.children ?? []).map(htmlText).joined()
        if name == "a", let href = (node as? XMLElement)?.attribute(forName: "href")?.stringValue,
           validExternalLink(href) != nil, !value.contains(href) {
            value += value.isEmpty ? href : " (" + href + ")"
        }
        if ["p", "div", "li", "blockquote", "pre"].contains(name), !value.hasSuffix("\n") { value += "\n" }
        return value
    }

    private nonisolated static func stableID(_ parts: [String]) -> UUID {
        let seed = (["flomo-native-v1"] + parts).map { "\($0.utf8.count):\($0)" }.joined()
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }

    private nonisolated static func readManifest(at url: URL) throws -> [PreparedNote] {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= 128 * 1024 * 1024,
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: bytes) else {
            throw ImportFailure.invalidManifest
        }
        guard manifest.version == 1, manifest.source == "flomo" else { throw ImportFailure.unsupportedVersion }

        let base = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let mediaRoot = base.appendingPathComponent("files", isDirectory: true)
        let date = ISO8601DateFormatter()
        let preciseDate = ISO8601DateFormatter()
        preciseDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var seen: Set<UUID> = []

        return try manifest.notes.enumerated().map { index, note in
            let ordinal = index + 1
            let link = note.link.flatMap(validExternalLink)
            guard seen.insert(note.id).inserted,
                  let created = preciseDate.date(from: note.createdAt) ?? date.date(from: note.createdAt),
                  !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !note.attachments.isEmpty,
                  note.link == nil || link != nil else {
                throw ImportFailure.invalidNote(ordinal)
            }
            var files: [URL] = []
            var missing: [String] = []
            for relative in note.attachments {
                if let file = localAttachment(relative, under: mediaRoot) { files.append(file) }
                else { missing.append(relative) }
            }
            return PreparedNote(ordinal: ordinal, id: note.id, text: note.text, date: created, link: link,
                                files: files, missingFiles: missing)
        }
    }

    private nonisolated static func localAttachment(_ relative: String, under root: URL) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count > 1, components.first.map(String.init) == root.lastPathComponent, !relative.contains("\\"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !relative.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              root.resolvingSymlinksInPath().standardizedFileURL.path == root.path else { return nil }
        let path = components.dropFirst().reduce(root) { url, part in url.appendingPathComponent(String(part)) }
        let file = path.resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey]),
              values.isRegularFile == true, values.volumeIsLocal == true,
              FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return file
    }

    private nonisolated static func validExternalLink(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              ["http", "https"].contains(scheme), !host.isEmpty, url.user == nil, url.password == nil,
              host != "flomoapp.com", !host.hasSuffix(".flomoapp.com") else { return nil }
        return url
    }

    private nonisolated static func prepareBatch(_ notes: [PreparedNote], in imports: URL) throws -> Batch {
        let manager = FileManager.default
        var directory: URL?
        var embeddedBudget = 32 * 1024 * 1024
        do {
            let records = try notes.map { note in
                // Folder exports can change while the preview is open.
                guard note.files.allSatisfy({ file in
                    file.resolvingSymlinksInPath().standardizedFileURL == file &&
                        (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }) else { throw ImportFailure.copyFile(note.ordinal) }
                let attachment: CaptureAttachment?
                if note.files.count == 1, let file = note.files.first, let image = embeddableImage(file, budget: embeddedBudget) {
                    attachment = .image(image)
                    embeddedBudget -= image.count
                } else if !note.files.isEmpty {
                    do {
                        if directory == nil {
                            try manager.createDirectory(at: imports, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                            let batch = imports.appendingPathComponent(UUID().uuidString, isDirectory: true)
                            try manager.createDirectory(at: batch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                            directory = batch
                        }
                        guard let directory else { throw ImportFailure.copyFile(note.ordinal) }
                        let recordFolder = directory.appendingPathComponent(note.id.uuidString, isDirectory: true)
                        let copied = try note.files.enumerated().map { index, file in
                            let slot = recordFolder.appendingPathComponent(String(index + 1), isDirectory: true)
                            try manager.createDirectory(at: slot, withIntermediateDirectories: true)
                            let destination = slot.appendingPathComponent(file.lastPathComponent)
                            try manager.copyItem(at: file, to: destination)
                            return destination
                        }
                        attachment = .files(copied)
                    } catch {
                        throw ImportFailure.copyFile(note.ordinal)
                    }
                } else {
                    attachment = nil
                }
                let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? attachment?.title ?? note.text : note.text
                return Capture(id: note.id, text: text, kind: .thought, link: note.link, createdAt: note.date,
                               dueDate: nil, completed: false, updatedAt: note.date, attachment: attachment, origin: .flomo)
            }
            return Batch(records: records, directory: directory)
        } catch {
            if let directory { try? manager.removeItem(at: directory) }
            throw error
        }
    }

    private nonisolated static func embeddableImage(_ file: URL, budget: Int) -> Data? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0,
              size <= min(8 * 1024 * 1024, budget),
              let data = try? Data(contentsOf: file), data.count == size,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?, identifier != UTType.pdf.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= 24_000_000 / height else { return nil }
        return data
    }
}
