import SwiftUI

@MainActor
final class PhoneShareReceiver: ObservableObject {
    @Published var issue: String?
    private var loading = false
    private var again = false

    func receive(in store: CaptureStore) async {
        if loading { again = true; return }
        loading = true
        issue = nil
        defer { loading = false }
        do {
            let folder = try SharedCapture.folder()
            repeat {
                again = false
                try await drain(in: folder, store: store)
            } while again
        } catch { issue = "暂时无法打开分享收件箱，请稍后重试。" }
    }

    func drain(in folder: URL, store: CaptureStore) async throws {
        let dirs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        var failures = 0
        for dir in dirs {
            let name = dir.lastPathComponent
            // A host can kill its extension without calling cancel. Only expire abandoned, unpublished stages.
            let prefix = ".staging-"
            if name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
               let modified = try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified.timeIntervalSinceNow < -86400 {
                try? FileManager.default.removeItem(at: dir)
                continue
            }
            guard let id = UUID(uuidString: name) else { continue }
            do {
                if !store.hasProcessed(id) {
                    let base = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
                    let (entry, selection) = try await Task.detached(priority: .userInitiated) {
                        let data = try Data(contentsOf: dir.appendingPathComponent("share.json"))
                        let entry = try JSONDecoder().decode(SharedCapture.self, from: data)
                        guard entry.id == id else { throw CocoaError(.fileReadCorruptFile) }
                        let files = try entry.files(in: dir)
                        let selection = files.isEmpty ? nil : try RecordAttachmentPicker.importFiles(files, addingTo: nil, directory: base)
                        return (entry, selection)
                    }.value
                    if store.hasProcessed(id) {
                        selection?.discard()
                    } else {
                        let category = entry.category
                        let schedule = entry.taskDateOverride
                        let instruction = entry.taskInstruction
                        let raw = instruction ?? entry.text
                        let keyword = entry.destination == nil ? CaptureClassifier.leadingEntryKeyword(in: raw) : nil
                        let content = CaptureMarkdown.tableTitle(in: raw) == nil ? keyword?.content ?? raw : raw
                        let parts = CaptureMarkdown.titleAndBody(content)
                        let title = parts?.title ?? content
                        let body = [parts?.markdown.trimmingCharacters(in: .newlines), instruction == nil ? nil : entry.materialText]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                        guard let saved = store.add(content, link: entry.link, id: id, capturedAt: entry.date,
                            kindOverride: category.kind(for: content, link: entry.link, hasAttachment: selection != nil),
                            attachment: selection?.attachment, inferDueDate: schedule == nil,
                            fallbackDueDate: schedule?.date, fallbackPrecision: schedule?.hasTime == true ? .time : .allDay,
                            formattedBody: (title,body),
                            quickMemoText: category.unified == .idea ? content : nil, origin: .phoneShare) else {
                            selection?.discard()
                            throw CocoaError(.fileWriteUnknown)
                        }
                        selection?.finish(keeping: saved.attachment)
                    }
                }
                try FileManager.default.removeItem(at: dir)
            } catch { failures += 1 }
        }
        if failures > 0 { issue = "有 \(failures) 条分享尚未处理完成。原内容已保留，可稍后重试。" }
    }
}
