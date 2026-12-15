import Foundation
import FlomoArchive

enum FlomoArchiveReader {
    enum Failure: LocalizedError {
        case invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "压缩包包含无法读取的文件、路径或链接，请重新导出。"
            case .tooLarge: return "压缩包超出容量限制，请解压后选择导出文件夹。"
            }
        }
    }

    // Write only plain files in a fresh private directory. No archive metadata is restored.
    static func unpack(_ zip: URL, into root: URL) throws {
        let maxFile = 256 * 1024 * 1024
        let maxTotal = 2 * 1024 * 1024 * 1024
        let manager = FileManager.default
        let input = try zip.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard input.isRegularFile == true, let size = input.fileSize, size <= maxTotal else { throw Failure.tooLarge }
        guard let archive = archive_read_new() else { throw Failure.invalid }
        defer { archive_read_free(archive) }
        guard archive_read_support_format_zip(archive) == 0,
              archive_read_open_filename(archive, zip.path, 64 * 1024) == 0 else { throw Failure.invalid }

        var count = 0
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(archive, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry,
                  let name = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
                  let relative = String(validatingUTF8: name), relative.utf8.count <= 4096,
                  archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil else { throw Failure.invalid }
            count += 1
            guard count <= 100_000 else { throw Failure.tooLarge }

            let kind = archive_entry_filetype(entry)
            let directory = kind == S_IFDIR
            guard directory || kind == S_IFREG else { throw Failure.invalid }
            var namePath = relative
            while namePath.hasPrefix("./") { namePath.removeFirst(2) }
            if directory, namePath.isEmpty || namePath == "." { continue }
            if directory, namePath.hasSuffix("/") { namePath.removeLast() }
            let parts = namePath.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 40, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !namePath.contains("\\"), !namePath.contains(":"),
                  !namePath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw Failure.invalid }
            let destination = parts.reduce(root) { $0.appendingPathComponent(String($1)) }
            if directory {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            let declared = archive_entry_size(entry)
            guard declared >= 0, declared <= maxFile, total + Int(declared) <= maxTotal else { throw Failure.tooLarge }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !manager.fileExists(atPath: destination.path),
                  manager.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw Failure.invalid
            }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var written = 0
            while true {
                let n = buffer.withUnsafeMutableBytes { archive_read_data(archive, $0.baseAddress, $0.count) }
                guard n >= 0 else { throw Failure.invalid }
                if n == 0 { break }
                written += n
                guard written <= declared else { throw Failure.invalid }
                try output.write(contentsOf: Data(buffer.prefix(n)))
            }
            guard written == declared else { throw Failure.invalid }
            total += written
        }
    }
}
