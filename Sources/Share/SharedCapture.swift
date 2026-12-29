import Foundation

/// The extension stages material in its own directory and publishes one ready
/// directory with an atomic rename. Only the main app edits captures.json.
struct SharedCapture: Codable, Sendable {
    var id = UUID()
    var date = Date()
    var fragments: [String] = []
    var urls: [URL] = []
    var filenames: [String] = []
    var note = ""
    var destination: CaptureCategory?

    // Absent in older shares and for automatic recognition. A present value
    // with no date means the user explicitly cleared the task deadline.
    struct TaskDate: Codable, Equatable, Sendable {
        var date: Date?
        var hasTime = false
    }
    var taskDate: TaskDate?

    var taskDateOverride: TaskDate? {
        guard category == .task else { return nil }
        if let taskDate { return taskDate }
        // A webpage's publication date and a screenshot's timestamp
        // describe the source. A plain sentence containing a URL can
        // still be a typed task, so check for an actual shared URL item.
        if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let webpage = destination == .task && !urls.isEmpty
            let filesOnly = !filenames.isEmpty && fragments.isEmpty && urls.isEmpty
            if webpage || filesOnly { return TaskDate(date: nil) }
        }
        return nil
    }

    static func folder() throws -> URL {
        #if BRACKET_PUBLIC_CN
        let group = PublicEdition.captureGroup
        #else
        let group = "group.com.neven.dotlist.mobile.capture"
        #endif
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw CocoaError(.fileWriteNoPermission) }
        let root = base.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    mutating func append(_ fragment: String) {
        let value = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, !fragments.contains(value) { fragments.append(value) }
    }

    mutating func append(_ url: URL) {
        guard ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return }
        if !urls.contains(url) { urls.append(url) }
    }

    var link: URL? { urls.first ?? CaptureClassifier.foundLink(in: fragments.joined(separator: "\n")) }
    // When sharing a web page as a task the user's own words describe the
    // action. Keep the page title and URL as reference, out of date parsing.
    var taskInstruction: String? {
        guard destination == .task else { return nil }
        let action = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return !action.isEmpty && link != nil ? action : nil
    }

    var materialText: String {
        var parts = fragments
        for url in urls where !parts.contains(where: { $0.contains(url.absoluteString) }) {
            parts.append(url.absoluteString)
        }
        return parts.joined(separator: "\n\n")
    }

    var text: String {
        let extra = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [materialText, extra].filter { !$0.isEmpty }
        return parts.isEmpty ? filenames.joined(separator: "、") : parts.joined(separator: "\n\n")
    }

    var category: CaptureCategory {
        if let destination { return destination }
        if let keyword = CaptureClassifier.leadingEntryKeyword(in: text) {
            return CaptureCategory(kind: keyword.kind)
        }
        if !filenames.isEmpty || link != nil { return .collection }
        let kind = CaptureClassifier.classify(text, capturedAt: date).kind
        return kind == .inbox ? .memo : CaptureCategory(kind: kind)
    }

    func publish(in root: URL) throws {
        guard !fragments.isEmpty || !urls.isEmpty || !filenames.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let stage = staging(in: root)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: stage.appendingPathComponent("share.json"), options: .atomic)
        try FileManager.default.moveItem(at: stage, to: root.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    func staging(in root: URL) -> URL { root.appendingPathComponent(".staging-" + id.uuidString, isDirectory: true) }

    func files(in directory: URL) throws -> [URL] {
        try filenames.enumerated().map { index, name in
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
            else { throw CocoaError(.fileReadInvalidFileName) }
            let file = directory.appendingPathComponent(String(index)).appendingPathComponent(name)
            guard file.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path ==
                    directory.resolvingSymlinksInPath().path,
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return file
        }
    }
}
