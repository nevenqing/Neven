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
    @State private var previewHeight: CGFloat?
    private var accent: Color {
        scheme == .dark ? Color(red: 0.58, green: 0.68, blue: 1) : Color(red: 0.22, green: 0.36, blue: 0.86)
    }

    // UIKit extracts a single image from a SwiftUI menu label.
    private static let recognitionIcons = [false, true].map { dark in
        let size = CGSize(width: 20, height: 20)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            AIEyeArt.draw(in: renderer.cgContext, rect: CGRect(origin: .zero, size: size),
                           ink: UIColor(BrandMarkArt.ink(dark: dark)).cgColor,
                           blue: UIColor(BrandMarkArt.blues(dark: dark)[0]).cgColor)
        }.withRenderingMode(.alwaysOriginal)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Only the preview and note scroll. Keep the task deadline
                // accessible even when the keyboard leaves a short sheet.
                ScrollView {
                    preview
                        .padding(.vertical, 14)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                }
                .frame(maxHeight: previewHeight)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                if session.ready {
                    Divider()
                    destinationControls
                        .padding(.vertical, 8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 22)
            .frame(maxHeight: .infinity, alignment: .top)
            .tint(accent)
            .navigationTitle("括号清单").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {Button("取消",action:session.cancel)}
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存",action:session.save).disabled(session.busy || !session.ready)
                }
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 14) {
            if session.busy { ProgressView("正在接收…").frame(maxWidth:.infinity) }
            if let issue = session.failure { Text(issue).foregroundStyle(.red).font(.callout) }
            if session.ready {
                HStack(alignment:.top,spacing:12) {
                    (session.draft.link != nil ? NevenActionIcon.link : session.draft.filenames.isEmpty ? .document : .attachment)
                        .image().foregroundStyle(accent).frame(width: 36, height: 36)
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
            }
        }
    }

    private var destinationControls: some View {
        let category = session.draft.category
        return VStack(spacing: 2) {
            HStack {
                NevenActionIcon.tray.label("存入").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button { session.draft.destination = nil } label: {
                        Label { Text("智能识别") } icon: {
                            Image(uiImage: Self.recognitionIcons[scheme == .dark ? 1 : 0]).renderingMode(.original)
                        }
                    }
                    Divider()
                    ForEach(CaptureCategory.filingDestinations) { c in
                        Button { session.draft.destination = c } label: { c.moduleGlyph.label(c.label) }
                    }
                } label: {
                    HStack(spacing:5) {
                        category.moduleGlyph.glyph(18)
                        Text(category.label)
                        NevenActionIcon.selector.image(15)
                    }.frame(minHeight:44)
                }
                .accessibilityIdentifier("shareDestination")
                .accessibilityValue(session.draft.destination == nil ? "智能识别" : "手动选择")
            }
            if category == .task {
                ShareTaskDateRow(draft: $session.draft)
            }
        }
    }

}

private struct ShareTaskDateRow: View {
    @Binding var draft: SharedCapture
    @Environment(\.calendar) private var calendar
    @State private var choosingDay = false

    private var suggestion: CaptureClassifier.DeadlineMatch? {
        guard draft.taskDateOverride == nil else { return nil }
        return CaptureClassifier.detectedDeadline(in: draft.taskInstruction ?? draft.text, capturedAt: draft.date)
    }

    var body: some View {
        let inferred = suggestion
        let selected = draft.taskDate ?? .init(date: inferred?.date, hasTime: inferred?.hasTime == true)
        let title = NevenActionIcon.calendar.label("完成时间")
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shareDeadlineLabel")
        let controls = actions(selected, period: inferred?.periodLabel)
            .fixedSize(horizontal: true, vertical: false)
        ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer()
                controls
            }
            VStack(alignment: .leading, spacing: 2) {
                title
                ScrollView(.horizontal, showsIndicators: false) { controls }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .sheet(isPresented: $choosingDay) {
            ShareDatePicker(initial: selected) { draft.taskDate = $0 }
        }
    }

    private func actions(_ selected: SharedCapture.TaskDate, period: String?) -> some View {
        HStack(spacing: 12) {
            if let date = selected.date {
                Button { choosingDay = true } label: {
                    HStack(spacing: 4) {
                        Text(dayLabel(date))
                        if selected.hasTime { Text(date, style: .time) }
                        else if let period { Text(period) }
                        NevenActionIcon.down.image(16)
                    }
                    .font(.callout)
                    .foregroundStyle(RecordTimeColor.deadline(date, calendar: calendar))
                    .frame(minHeight: 44)
                }.accessibilityIdentifier("shareEditDate")
                Button { draft.taskDate = .init(date: nil) } label: {
                    NevenActionIcon.clear.image(19).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("清除日期").accessibilityIdentifier("shareClearDate")
            } else {
                shortcut("今天", offset: 0).accessibilityIdentifier("shareToday")
                shortcut("明天", offset: 1).accessibilityIdentifier("shareTomorrow")
                Button { choosingDay = true } label: {
                    Text("自选时间").frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("shareCustomDate")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout.weight(.medium))
        .frame(minHeight: 44)
    }

    private func shortcut(_ title: String, offset: Int) -> some View {
        Button {
            let today = calendar.startOfDay(for: Date())
            draft.taskDate = .init(date: calendar.date(byAdding: .day, value: offset, to: today))
        } label: {
            Text(title).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
    }

    private func dayLabel(_ date: Date) -> String {
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInTomorrow(date) { return "明天" }
        return date.formatted(.dateTime.year().month().day())
    }
}

private struct ShareDatePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var day: Date
    @State private var timed: Bool
    let apply: (SharedCapture.TaskDate) -> Void

    init(initial: SharedCapture.TaskDate, apply: @escaping (SharedCapture.TaskDate) -> Void) {
        _day = State(initialValue: initial.date ?? Date())
        _timed = State(initialValue: initial.hasTime)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("日期", selection: $day, displayedComponents: .date)
                    .datePickerStyle(.graphical).listRowInsets(EdgeInsets())
                Toggle("时间", isOn: $timed)
                if timed {
                    DatePicker("截止时间", selection: $day, displayedComponents: .hourAndMinute)
                }
            }
            .navigationTitle("完成时间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        let date = timed ? calendar.dateInterval(of: .minute, for: day)?.start ?? day : calendar.startOfDay(for: day)
                        apply(.init(date: date, hasTime: timed))
                        dismiss()
                    }.accessibilityIdentifier("shareApplyDate")
                }
            }
        }
        .presentationDetents([.height(550), .large])
    }
}
