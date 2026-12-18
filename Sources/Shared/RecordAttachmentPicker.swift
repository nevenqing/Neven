#if os(macOS)
import AppKit
#endif
import Foundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum RecordAttachmentPicker {
    enum Input: Sendable {
        case file(URL)
        case image(Data)
    }

    #if os(macOS)
    /// Snapshot the user-initiated paste or drop before other apps can change its contents.
    static func inputs(from pasteboard: NSPasteboard) -> [Input] {
        let fileURLs = files(from: pasteboard)
        if !fileURLs.isEmpty { return fileURLs.map(Input.file) }
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .init(UTType.gif.identifier), .tiff]
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            guard let type = item.availableType(from: imageTypes), let data = item.data(forType: type), !data.isEmpty else { return nil }
            return .image(data)
        }
    }

    static func files(from pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    #endif

    struct Selection: Sendable {
        let attachment: CaptureAttachment
        let directory: URL

        /// Only prune files staged by this selection, after the store confirms a successful save.
        func finish(keeping attachment: CaptureAttachment?) {
            let files: [URL]
            if case .files(let urls) = attachment { files = urls } else { files = [] }
            let kept = Set(files.map { $0.standardizedFileURL.deletingLastPathComponent() })
            let root = directory.standardizedFileURL
            guard kept.contains(where: { $0.deletingLastPathComponent() == root }) else { discard(); return }
            if let slots = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for slot in slots where !kept.contains(slot.standardizedFileURL) {
                    try? FileManager.default.removeItem(at: slot)
                }
            }
        }

        /// The editor calls this if the imported files never become part of a saved record.
        func discard() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    #if os(macOS)
    static func present(addingTo existing: CaptureAttachment?, completion: @escaping (Result<Selection, Error>) -> Void) {
        chooseFiles { urls in
            guard !urls.isEmpty else { completion(.failure(CancellationError())); return }
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try importFiles(urls, addingTo: existing) }
                }.value
                completion(result)
            }
        }
    }

    static func chooseFiles(_ completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "添加附件"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let urls = panel.urls
            completion(response == .OK ? urls : [])
        }
        if let window = NSApp.keyWindow, !(window is NSPanel), window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
    #endif

    nonisolated static func importFiles(
        _ urls: [URL], addingTo existing: CaptureAttachment?, directory: URL? = nil
    ) throws -> Selection {
        try importItems(urls.map(Input.file), addingTo: existing, directory: directory)
    }

    nonisolated static func importItems(
        _ items: [Input], addingTo existing: CaptureAttachment?, directory: URL? = nil
    ) throws -> Selection {
        guard !items.isEmpty else { throw CancellationError() }
        let manager = FileManager.default
        let attachments: URL
        if let directory {
            attachments = directory
        } else {
            guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw ImportError.storageUnavailable
            }
            attachments = support.appendingPathComponent("\(NevenStorage.folder)/Attachments", isDirectory: true)
        }

        let identifier = UUID().uuidString
        let staging = attachments.appendingPathComponent(".staging-\(identifier)", isDirectory: true)
        let destination = attachments.appendingPathComponent(identifier, isDirectory: true)
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw ImportError.storageUnavailable
        }
        defer { try? manager.removeItem(at: staging) }

        var combined: [URL] = []
        switch existing {
        case .files(let files):
            combined = files
        case .image(let data):
            let subdirectory = "existing"
            let filename = try materialize(data, in: staging.appendingPathComponent(subdirectory, isDirectory: true))
            combined.append(destination.appendingPathComponent(subdirectory, isDirectory: true).appendingPathComponent(filename))
        case nil:
            break
        }

        for (index, input) in items.enumerated() {
            let subdirectory = String(index)
            let slot = staging.appendingPathComponent(subdirectory, isDirectory: true)
            let filename: String
            switch input {
            case .file(let url): filename = try copy(url, to: slot)
            case .image(let data): filename = try materialize(data, in: slot, baseName: "粘贴图片")
            }
            combined.append(destination.appendingPathComponent(subdirectory, isDirectory: true).appendingPathComponent(filename))
        }

        do {
            try manager.moveItem(at: staging, to: destination)
        } catch {
            throw ImportError.storageUnavailable
        }
        return Selection(attachment: .files(combined), directory: destination)
    }

    nonisolated private static func copy(_ url: URL, to folder: URL) throws -> String {
        let name = url.lastPathComponent
        guard url.isFileURL, url.host.map({ $0.isEmpty || $0 == "localhost" }) != false,
              !name.isEmpty, name != ".", name != ".." else { throw ImportError.invalidFile(name) }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(iOS)
        var error: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
            result = Result { try copyLocalFile(readable, named: name, to: folder) }
        }
        if let error { throw error }
        guard let result else { throw ImportError.invalidFile(name) }
        return try result.get()
        #else
        return try copyLocalFile(url, named: name, to: folder)
        #endif
    }

    nonisolated private static func copyLocalFile(_ url: URL, named name: String, to folder: URL) throws -> String {
        let source = url.resolvingSymlinksInPath()
        let values = try? source.resourceValues(forKeys: [.volumeIsLocalKey])
        var info = stat()
        guard values?.volumeIsLocal == true,
              source.withUnsafeFileSystemRepresentation({ path in path.map { Darwin.lstat($0, &info) } ?? -1 }) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ImportError.invalidFile(name) }

        do {
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let target = folder.appendingPathComponent(name)
            try manager.copyItem(at: source, to: target)
            let copied = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard copied.isRegularFile == true, copied.isSymbolicLink != true else { throw ImportError.invalidFile(name) }
        } catch {
            throw ImportError.fileCopyFailed(name)
        }
        return name
    }

    nonisolated private static func materialize(_ data: Data, in folder: URL, baseName: String = "原有图片") throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?, identifier != UTType.pdf.identifier,
              let fileExtension = UTType(identifier)?.preferredFilenameExtension else {
            throw ImportError.originalImageUnreadable
        }
        let name = "\(baseName).\(fileExtension)"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            throw ImportError.originalImageUnreadable
        }
        return name
    }

    private enum ImportError: LocalizedError {
        case storageUnavailable, invalidFile(String), fileCopyFailed(String), originalImageUnreadable

        var errorDescription: String? {
            switch self {
            case .storageUnavailable: "无法保存附件。请检查本机可用空间和权限。"
            case .invalidFile(let name): "无法读取「\(name)」。请选择本机已下载的普通文件。"
            case .fileCopyFailed(let name): "无法保存「\(name)」。请检查文件权限和本机可用空间。"
            case .originalImageUnreadable: "无法转换原有图片，原有附件已保留。"
            }
        }
    }
}


extension CaptureAttachment {
    func removingItem(at index: Int) -> CaptureAttachment? {
        switch self {
        case .image: return index == 0 ? nil : self
        case .files(var files):
            guard files.indices.contains(index) else { return self }
            files.remove(at: index)
            return files.isEmpty ? nil : .files(files)
        }
    }
}
