import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor
final class PhoneAttachmentDraft: ObservableObject {
    @Published private(set) var attachment: CaptureAttachment?
    @Published private(set) var isImporting = false
    @Published var failure: String?
    private var selections: [RecordAttachmentPicker.Selection] = []
    private var originalAttachment: CaptureAttachment?
    private var revision = UUID()
    private(set) var removedItem = false

    init(_ attachment: CaptureAttachment? = nil) {
        self.attachment = attachment
        originalAttachment = attachment
    }

    var importIDs: [UUID] {
        selections.compactMap { UUID(uuidString: $0.directory.lastPathComponent) }
    }

    func restore(_ saved: CaptureAttachment?, ids: [UUID], directory: URL) {
        let root = directory.appendingPathComponent("Attachments", isDirectory: true)
        if case .files(let urls) = saved {
            attachment = .files(urls.map { CaptureFolderExchange.relocatedImportedFile(for: $0, localDirectory: directory) ?? $0 })
        } else { attachment = saved }
        selections = ids.map { .init(attachment: attachment ?? .files([]), directory: root.appendingPathComponent($0.uuidString)) }
    }

    var hasChanges: Bool { attachment != originalAttachment }
    var includesImports: Bool { !selections.isEmpty }

    var names: [String] {
        switch attachment {
        case .files(let urls): urls.map(\.lastPathComponent)
        case .image: ["图片"]
        case nil: []
        }
    }

    func finish(keeping saved: CaptureAttachment?) {
        selections.forEach { $0.finish(keeping: saved) }
        selections.removeAll()
        originalAttachment = saved
        attachment = saved
        removedItem = false
    }

    func startEditing(_ existing: CaptureAttachment?) {
        guard !isImporting, selections.isEmpty else { return }
        failure = nil
        originalAttachment = existing
        attachment = existing
        removedItem = false
    }

    func remove(at index: Int) {
        guard !isImporting, let attachment, (0..<attachment.count).contains(index) else { return }
        removedItem = true
        self.attachment = attachment.removingItem(at: index)
    }

    func discard() {
        revision = UUID()
        isImporting = false
        selections.forEach { $0.discard() }
        selections.removeAll()
        attachment = originalAttachment
        removedItem = false
        failure = nil
    }

    func add(in directory: URL, from loadFiles: () async throws -> [URL]) async {
        guard !isImporting else { return }
        let revision = self.revision
        isImporting = true
        failure = nil
        defer { if revision == self.revision { isImporting = false } }
        do {
            let files = try await loadFiles()
            guard !files.isEmpty, revision == self.revision else { return }
            let existing = attachment
            let selection = try await Task.detached(priority: .userInitiated) {
                try RecordAttachmentPicker.importFiles(files, addingTo: existing,
                                                       directory: directory.appendingPathComponent("Attachments", isDirectory: true))
            }.value
            guard revision == self.revision else { selection.discard(); return }
            attachment = selection.attachment
            selections.append(selection)
        } catch is CancellationError {
        } catch {
            guard revision == self.revision else { return }
            failure = "无法添加附件。\(error.localizedDescription)"
        }
    }
}

struct PhoneEditorAttachments: View {
    let attachment: CaptureAttachment
    let directory: URL
    @ObservedObject var sync: CaptureFolderSync
    let editing: Bool
    let busy: Bool
    var compact = false
    let remove: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Two positions can refer to the same synced file. A replacement at the
    // same position must also reset the preview's resolved URL.
    private struct FileIdentity: Hashable {
        let index: Int
        let url: URL
    }

    private var thumbnail: CGSize {
        compact ? CGSize(width: editing ? 90 : 62, height: 44) : CGSize(width: 90, height: 64)
    }

    private var showsInlineImages: Bool {
        guard !editing, !compact else { return false }
        switch attachment {
        case .image: return true
        case .files(let files): return files.contains { AttachmentFileKind($0) == .image }
        }
    }

    var body: some View {
        if showsInlineImages {
            LazyVStack(alignment: .leading, spacing: 8) { items(inline: true) }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 8) { items(inline: false) }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("phoneAttachmentStrip")
        }
    }

    @ViewBuilder
    private func items(inline: Bool) -> some View {
        switch attachment {
        case .image(let data):
            tile(name: "图片", index: 0, visual: true) {
                PhonePreviewImage(source: .data(data), height: thumbnail.height, compact: !inline)
                    .frame(width: inline ? nil : thumbnail.width, height: inline ? nil : thumbnail.height)
            }
        case .files(let files):
            ForEach(Array(files.enumerated()), id: \.offset) { index, url in
                let kind = AttachmentFileKind(url)
                let visual = kind == .image || kind == .video
                let full = inline && kind == .image
                tile(name: url.lastPathComponent, index: index, visual: visual) {
                    PhonePreviewFile(url: url, height: thumbnail.height, localDirectory: directory, sync: sync,
                                     compact: !full, imagePixelLimit: files.count == 1 ? 2560 : 1280)
                        .frame(width: full ? nil : (visual ? thumbnail.width : 136))
                        .frame(minHeight: visual ? thumbnail.height : 44)
                        .padding(.leading, visual ? 0 : 6)
                        .padding(.trailing, visual || editing ? 0 : 6)
                }
                .id(FileIdentity(index: index, url: url))
                .transition(reduceMotion ? .identity : .scale(scale: 0.9).combined(with: .opacity))
            }
        }
    }

    private func removeItem(_ index: Int) {
        guard !busy else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { remove(index) }
    }

    private func tile<Content: View>(name: String, index: Int, visual: Bool,
                                     @ViewBuilder content: () -> Content) -> some View {
        let preview = content()
            .clipShape(.rect(cornerRadius: 9))
            .contextMenu {
                Button(role: .destructive) { removeItem(index) } label: {
                    NevenActionIcon.remove.label("移除附件")
                }
                .disabled(busy)
            }
        let close = Button { removeItem(index) } label: {
            NevenActionIcon.close.image(visual ? 12 : 16)
                .foregroundStyle(visual ? Color.white : Color.secondary)
                .frame(width: 16, height: 16)
                .background(visual ? Color.black.opacity(0.55) : Color.clear, in: Circle())
                .padding(4)
                .frame(width: 44, height: 44, alignment: visual ? .topTrailing : .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel("移除附件 " + name)
        .accessibilityIdentifier("phoneRemoveAttachment-\(index)")

        return HStack(spacing: 0) {
            preview.overlay(alignment: .topTrailing) {
                if editing && visual { close }
            }
            if editing && !visual { close }
        }
        .padding(4)
        .background(visual ? Color.clear : PhonePalette.canvas, in: .rect(cornerRadius: 13))
    }
}

struct PhoneAttachmentButton: View {
    @ObservedObject var draft: PhoneAttachmentDraft
    let directory: URL
    var iconOnly = false
    var allowsCamera = false
    let prepare: () -> Void
    let resumeEditing: () -> Void
    @State private var choosingFiles = false
    @State private var choosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var showingCamera = false

    var body: some View {
        Menu {
            Button {
                prepare()
                choosingPhotos = true
            } label: { NevenActionIcon.photo.label("照片或视频") }
            if allowsCamera && UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    prepare()
                    showingCamera = true
                } label: { NevenActionIcon.camera.label("拍照") }
            }
            Button {
                prepare()
                choosingFiles = true
            } label: { NevenActionIcon.folder.label("从文件选择") }
        } label: {
            if draft.isImporting {
                ProgressView().frame(width: 44, height: 44)
            } else if iconOnly {
                NevenActionIcon.attachment.control()
            } else {
                NevenActionIcon.attachment.label("添加附件")
                    .frame(minHeight: 44)
            }
        }
        .accessibilityLabel("添加附件")
        .accessibilityIdentifier("phoneAddAttachment")
        .disabled(draft.isImporting)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task { await draft.add(in: directory) { try result.get() } }
        }
        .photosPicker(isPresented: $choosingPhotos, selection: $photos, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .fullScreenCover(isPresented: $showingCamera, onDismiss: resumeEditing) {
            PhoneAttachmentCamera { image in
                showingCamera = false
                guard let image else { return }
                Task { await importPhoto(image) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: choosingFiles) { wasPresented, presented in
            if wasPresented && !presented { resumeEditing() }
        }
        .onChange(of: choosingPhotos) { wasPresented, presented in
            if wasPresented && !presented { resumeEditing() }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var files: [URL] = []
                defer {
                    for url in files { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                }
                await draft.add(in: directory) {
                    for item in items {
                        guard let file = try await item.loadTransferable(type: PickedPhotoFile.self) else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        files.append(file.url)
                    }
                    return files
                }
            }
        }
    }

    private func importPhoto(_ image: UIImage) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        await draft.add(in: directory) {
            guard let data = image.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("照片.jpg")
            try data.write(to: file)
            return [file]
        }
    }
}

private struct PhoneAttachmentCamera: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (UIImage?) -> Void

        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    }
}

private struct PickedPhotoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try copy($0) }
        FileRepresentation(importedContentType: .movie) { try copy($0) }
    }

    private static func copy(_ file: ReceivedTransferredFile) throws -> PickedPhotoFile {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let target = directory.appendingPathComponent(file.file.lastPathComponent)
        do { try manager.copyItem(at: file.file, to: target) }
        catch { try? manager.removeItem(at: directory); throw error }
        return PickedPhotoFile(url: target)
    }
}
