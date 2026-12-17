import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let session = ShareSession()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: view.bounds.width, height: 360)
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .large : .medium
            sheet.prefersGrabberVisible = true
        }
        let host = UIHostingController(rootView: ShareCompose(session: session))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        session.context = extensionContext
        session.load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { session.discard() }
    }
}

@MainActor
final class ShareSession: ObservableObject {
    weak var context: NSExtensionContext?
    @Published var draft = SharedCapture()
    @Published private(set) var busy = true
    @Published private(set) var failure: String?
    @Published private(set) var ready = false
    private var work: Task<Void,Never>?
    private var folder: URL?

    func load() {
        busy = true
        failure = nil
        work = Task {
            do {
                let root = try SharedCapture.folder()
                folder = root
                let stage = draft.staging(in: root)
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                for item in context?.inputItems as? [NSExtensionItem] ?? [] {
                    if let value = item.attributedContentText?.string { draft.append(value) }
                    for provider in item.attachments ?? [] {
                        try Task.checkCancellation()
                        try await ingest(provider, stage: stage)
                    }
                }
                try Task.checkCancellation()
                guard !draft.text.isEmpty else { throw CocoaError(.fileReadUnsupportedScheme) }
                ready = true
            } catch is CancellationError {
                return
            } catch {
                if let folder { try? FileManager.default.removeItem(at: draft.staging(in: folder)) }
                failure = "未能完整读取分享内容，请返回原应用重试。"
            }
            busy = false
        }
    }

    private func ingest(_ provider: NSItemProvider, stage: URL) async throws {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if !types.contains(.fileURL), provider.canLoadObject(ofClass: NSURL.self),
           let url = try? await provider.sharedURL(), !url.isFileURL, ["http","https"].contains(url.scheme?.lowercased() ?? "") {
            draft.append(url)
            if let title = provider.suggestedName, title != url.absoluteString { draft.append(title) }
            if types.contains(.plainText), let text = try? await provider.sharedText() { draft.append(text) }
            return
        }
        if !types.contains(.fileURL), types.contains(where: { $0.conforms(to: .text) }),
           let text = try? await provider.sharedText() {
            draft.append(text)
            return
        }
        let fileType = types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        guard let type = fileType ?? (types.contains(.fileURL) ? UTType.fileURL : nil) else {
            throw CocoaError(.fileReadUnknown)
        }
        let destination = stage.appendingPathComponent(String(draft.filenames.count), isDirectory: true)
        let filename = try await provider.stageFile(type, in: destination)
        try Task.checkCancellation()
        draft.filenames.append(filename)
    }

    func save() {
        guard ready, !busy, let folder, let context else { return }
        busy = true
        do {
            try draft.publish(in: folder)
            context.completeRequest(returningItems: nil)
        } catch {
            busy = false
            failure = "没有保存成功，请检查可用空间后重试。"
        }
    }

    func discard() {
        work?.cancel()
        if let folder { try? FileManager.default.removeItem(at: draft.staging(in: folder)) }
    }

    func cancel() {
        discard()
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}

extension NSItemProvider {
    func sharedURL() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            loadObject(ofClass: NSURL.self) { item, error in
                if let url = item as? URL { continuation.resume(returning: url) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    func sharedText() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            loadObject(ofClass: NSString.self) { item, error in
                if let text = item as? String { continuation.resume(returning: text) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    // The URL from the host may stop existing once the callback returns.
    func stageFile(_ type: UTType, in directory: URL) async throws -> String {
        let suggestion = suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            let stage: @Sendable (URL?, Error?) -> Void = { original, error in
                do {
                    guard let original, original.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                    let scoped = original.startAccessingSecurityScopedResource()
                    defer { if scoped { original.stopAccessingSecurityScopedResource() } }
                    let attributes = try original.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
                    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
                    var name = suggestion.flatMap { URL(fileURLWithPath: $0).lastPathComponent } ?? original.lastPathComponent
                    if name.isEmpty || name == "." || name == ".." || name == "/" { name = "附件" }
                    let suffix = original.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : original.pathExtension
                    if !suffix.isEmpty, (name as NSString).pathExtension.isEmpty { name += "." + suffix }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                    try FileManager.default.copyItem(at: original, to: directory.appendingPathComponent(name))
                    continuation.resume(returning: name)
                } catch { continuation.resume(throwing: error) }
            }
            if type == .fileURL {
                loadObject(ofClass: NSURL.self) { value, error in stage(value as? URL, error) }
            } else {
                loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: stage)
            }
        }
    }
}

private struct ShareCompose: View {
    @ObservedObject var session: ShareSession
    @Environment(\.colorScheme) private var scheme
    private var accent: Color {
        scheme == .dark ? Color(red: 0.58, green: 0.68, blue: 1) : Color(red: 0.22, green: 0.36, blue: 0.86)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    if session.busy { ProgressView("正在接收…").frame(maxWidth:.infinity) }
                    if let issue = session.failure { Text(issue).foregroundStyle(.red).font(.callout) }
                    if session.ready {
                        HStack(alignment:.top,spacing:12) {
                            NevenActionIcon.named(session.draft.link != nil ? "link" : session.draft.filenames.isEmpty ? "text.quote" : "paperclip")
                                .font(.title3).foregroundStyle(accent).frame(width:36,height:36)
                                .background(accent.opacity(0.09),in:.rect(cornerRadius:10))
                            VStack(alignment:.leading,spacing:5) {
                                Text(session.draft.fragments.first ?? session.draft.link?.absoluteString ?? session.draft.filenames.joined(separator:"、"))
                                    .font(.body.weight(.medium)).lineLimit(4).truncationMode(.tail)
                                if let host = session.draft.link?.host {
                                    Text(host).foregroundStyle(.secondary).lineLimit(1).font(.footnote)
                                }
                                if !session.draft.filenames.isEmpty {
                                    Text("\(session.draft.filenames.count) 个附件").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Divider()
                        TextField("添加备注…",text:$session.draft.note,axis:.vertical)
                            .lineLimit(2...7).accessibilityIdentifier("shareComment")
                        Divider()
                        HStack {
                            Label("存入",systemImage:"tray").foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Button("智能识别") { session.draft.destination=nil }
                                ForEach(CaptureCategory.filingDestinations) { c in
                                    Button { session.draft.destination = c } label: { c.moduleGlyph.label(c.label) }
                                }
                            } label: {
                                HStack(spacing:5) {
                                    if let destination = session.draft.destination {
                                        destination.moduleGlyph.glyph(18)
                                    } else { Image(systemName: "sparkles") }
                                    Text(session.draft.category.label)
                                    Image(systemName:"chevron.up.chevron.down").font(.caption)
                                }.frame(minHeight:44)
                            }
                        }
                    }
                }.padding(22)
            }
            .tint(accent)
            .navigationTitle("Neven").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("取消",action:session.cancel)}
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存",action:session.save).disabled(session.busy || !session.ready)
                }
            }
        }
    }
}
