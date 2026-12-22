import UniformTypeIdentifiers
import AppKit
import ApplicationServices
import Carbon
import SwiftUI

@MainActor
final class ClipboardShelfController: ObservableObject {
    @Published private(set) var openToken = UUID()
    @Published private(set) var notice: String?
    struct PasteFailure {
        let entryID: UUID
        let reason: String
        var needsPermission = false
        var needsImage = false
    }
    @Published private(set) var pasteFailure: PasteFailure?
    private var resumeAfterPermission = false
    @Published private(set) var scale: CGFloat = 1
    @Published private(set) var shortcutAvailable = false
    @Published private(set) var shortcutLabel = NativeShortcut.clipboardDefault.label
    private let attachmentDirectory: URL?
    private var savingEntries: Set<UUID> = []
    private var savedNoticeTask: Task<Void, Never>?
    private let store: ClipboardStore
    var clipboardStore: ClipboardStore { store }
    var openInboxRecord: ((UUID) -> Void)?
    private let inbox: CaptureStore
    private var panel: ShelfPanel?
    private var shortcut: GlobalShortcut?
    private var activeShortcut: NativeShortcut?
    private var hasStarted = false
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private var restoreTask: Task<Void, Never>?
    private var outsideMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var isShowingPanel = false
    private static let panelHeight: CGFloat = 198
    private static let pasteAction = NSSelectorFromString("paste:")

    private enum PasteDestination {
        case ownResponder(NSWindow, NSResponder)
        case external(NSRunningApplication, menu: AXUIElement?)
    }

    init(store: ClipboardStore, inbox: CaptureStore, attachmentDirectory: URL? = nil) {
        self.store = store
        self.inbox = inbox
        self.attachmentDirectory = attachmentDirectory
    }

    func start(shortcut binding: NativeShortcut = .clipboardDefault) {
        store.start()
        guard !hasStarted else { return }
        hasStarted = true
        applyShortcut(binding)
        Task { await migrateReferencedFiles() }
    }

    @discardableResult
    func applyShortcut(_ binding: NativeShortcut) -> Bool {
        if let activeShortcut, shortcutAvailable,
           activeShortcut.keyCode == binding.keyCode, activeShortcut.modifiers == binding.modifiers { return true }
        let previous = activeShortcut
        shortcut?.unregister()
        shortcut = nil
        activeShortcut = nil
        let changed = registerShortcut(binding)
        if !changed, let previous { _ = registerShortcut(previous) }
        shortcutAvailable = shortcut?.isRegistered == true
        return changed
    }

    private func registerShortcut(_ binding: NativeShortcut) -> Bool {
        let registration = GlobalShortcut(keyCode: binding.keyCode, modifiers: binding.modifiers, identifier: 2) { [weak self] in
            self?.toggle()
        }
        guard registration.isRegistered else { return false }
        shortcut = registration
        activeShortcut = binding
        shortcutLabel = binding.label
        return true
    }

    func requestPasteAccess() {
        guard !CGPreflightPostEventAccess() else { return }
        resumeAfterPermission = pasteFailure != nil
        close()
        if AXIsProcessTrusted() {
            guard !CGRequestPostEventAccess() else { return }
        } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            guard !AXIsProcessTrustedWithOptions(options as CFDictionary) else { return }
        }
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }

    func toggle() {
        if panel?.isVisible == true {
            close()
        } else {
            show()
        }
    }

    func show() {
        show(for: NSWorkspace.shared.frontmostApplication, window: NSApp.keyWindow,
             responder: NSApp.keyWindow?.firstResponder)
    }

    func show(for sourceApp: NSRunningApplication?, window: NSWindow?, responder: NSResponder?) {
        guard panel?.isVisible != true else { return }
        isShowingPanel = true
        defer { isShowingPanel = false }
        restoreTask?.cancel()
        notice = nil
        let resume = resumeAfterPermission && previousApp?.processIdentifier == sourceApp?.processIdentifier
        resumeAfterPermission = false
        if !resume { pasteFailure = nil }
        previousApp = sourceApp
        previousWindow = nil
        previousResponder = nil
        if previousApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousWindow = window
            previousResponder = responder
        }
        store.checkForChanges()
        let panel = panel ?? makePanel()
        place(panel)
        if !resume { openToken = UUID() }
        panel.orderFrontRegardless()
        panel.makeKey()
        monitorOutsideClicks()
    }

    func close() {
        restoreTask?.cancel()
        hidePanel()
    }

    func dismissForInbox() {
        // The card menu owns a separate window while it is open over the shelf.
        guard !isShowingPanel, let panel, panel.isVisible, RecordMenuTracking.window !== panel else { return }
        close()
    }

    private func use(_ entryID: UUID) {
        restoreTask?.cancel()
        notice = nil
        pasteFailure = nil
        store.clearError()
        guard let target = previousApp, !target.isTerminated,
              target.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            failPaste(entryID, "目标应用已关闭或切换，请回到原应用后重试。")
            return
        }

        let destination: PasteDestination
        if target.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            guard let window = previousWindow, window.isVisible, let responder = previousResponder,
                  responder.responds(to: Self.pasteAction) else {
                failPaste(entryID, "原位置不能粘贴，请先将光标放入输入框。")
                return
            }
            destination = .ownResponder(window, responder)
        } else {
            guard !IsSecureEventInputEnabled() else {
                failPaste(entryID, "当前输入位置开启了安全输入，无法直接粘贴。")
                return
            }
            let trusted = AXIsProcessTrusted()
            let menu = trusted ? ClipboardPasteMenu.item(in: target.processIdentifier) : nil
            guard menu != nil || CGPreflightPostEventAccess() else {
                failPaste(entryID, trusted ? "此应用需要发送按键的权限。" : "macOS 尚未授权 Dot清单 直接粘贴。", needsPermission: true)
                return
            }
            destination = .external(target, menu: menu)
        }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
            failPaste(entryID, "目标应用已切换，请回到原应用后重试。")
            return
        }
        store.checkForChanges()
        guard let entry = entry(for: entryID), let count = store.preparePaste(entry) else {
            failPaste(entryID, store.errorMessage ?? notice ?? "无法将这条记录写入剪贴板。", needsImage: store.weChatExport(for: entryID) != nil)
            return
        }
        let preferKey = store.weChatExport(for: entryID) != nil || (entry.kind == .image && entry.sourceBundleID?.lowercased() == "com.tencent.xinwechat")
        hidePanel()
        switch destination {
        case let .ownResponder(window, responder):
            if window.isKeyWindow, window.firstResponder === responder,
               responder.tryToPerform(Self.pasteAction, with: nil) {
                ClipboardPasteFeedback.play()
            } else {
                failPaste(entryID, "原位置未接受粘贴，请确认光标在输入框内。")
            }
        case let .external(app, menu):
            restoreTask = Task { [weak self] in
                await self?.pasteAfterFocusRestores(entryID, to: app, menu: preferKey && CGPreflightPostEventAccess() ? nil : menu, clipboardCount: count)
            }
        }
    }

    private func copy(_ entryID: UUID) {
        pasteFailure = nil
        store.clearError()
        store.checkForChanges()
        guard let entry = entry(for: entryID), store.preparePaste(entry) != nil else {
            failPaste(entryID, store.errorMessage ?? notice ?? "无法将这条记录写入剪贴板。", needsImage: store.weChatExport(for: entryID) != nil)
            return
        }
        close()
    }

    func chooseOriginal(_ id: UUID, folder: Bool) {
        guard let file = store.weChatExport(for: id) else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = folder
        picker.canChooseFiles = !folder
        picker.canCreateDirectories = false
        if folder {
            picker.message = "请选择微信临时图片文件夹 RWTemp。仅保存你复制的图片，不扫描其他文件。授权后回到输入框按 ⌘V。"
            picker.prompt = "允许读取"
            picker.directoryURL = store.weChatFolder(for: id)
        } else {
            picker.message = "选中这张微信原图后，回到输入框按 ⌘V 粘贴。"
            picker.prompt = "复制原图"
            picker.allowedContentTypes = [.png, .jpeg]
            picker.directoryURL = file.deletingLastPathComponent()
            picker.nameFieldStringValue = file.lastPathComponent
        }
        let revision = store.currentChangeCount
        close()
        Task {
            NSApp.activate()
            guard await picker.begin() == .OK, let selected = picker.url else { return }
            if folder && !store.authorizeWeChatFolder(selected, for: id) {
                failPaste(id, "未获得授权，请选中这张图片所在的 RWTemp 文件夹。", needsImage: true)
                return
            }
            guard revision == store.currentChangeCount else {
                failPaste(id, "剪贴板已变化，已保留新内容。")
                return
            }
            if !store.copyAuthorizedImage(folder ? file : selected, for: id) {
                failPaste(id, "未能读取对应原图，请在微信里重新复制。", needsImage: true)
            }
        }
    }

    func preview(_ entryID: UUID, match: String = "") {
        notice = nil
        guard let entry = entry(for: entryID) else { return }
        var preview: (files: [URL], temporaryDirectory: URL?)
        switch entry.kind {
        case .file:
            preview = ClipboardPreview.previewFiles(entry.fileURLs)
            if preview.files.isEmpty,
               let id = entry.inboxCaptureID,
               case .files(let savedFiles) = inbox.records.first(where: { $0.id == id })?.attachment {
                preview = ClipboardPreview.previewFiles(savedFiles)
            }
        case .image:
            guard let data = store.imageData(for: entry) else {
                notice = "这条记录的图片无法读取。"
                return
            }
            do {
                let file = try ClipboardPreview.temporaryImageFile(data, type: entry.imageInfo?.pasteboardType)
                preview = ([file], file.deletingLastPathComponent())
            } catch {
                notice = "这张图片无法预览。"
                return
            }
        case .text, .link:
            OutsideDismissPreview.shared.show(text: entry.text ?? entry.linkURL?.absoluteString ?? "", match: match, parent: panel)
            return
        }
        guard !preview.files.isEmpty else {
            notice = "没有可读取的本地文件。"
            return
        }
        OutsideDismissPreview.shared.show(files: preview.files, parent: panel) {
            if let directory = preview.temporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        }
    }

    private func pasteAfterFocusRestores(_ entryID: UUID, to target: NSRunningApplication, menu: AXUIElement?, clipboardCount: Int) async {
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        var readyChecks = 0
        for _ in 0..<50 {
            guard !Task.isCancelled else { return }
            guard !target.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
                failPaste(entryID, "目标应用已关闭或切换。")
                return
            }
            guard store.currentChangeCount == clipboardCount else {
                failPaste(entryID, "系统剪贴板已被其他内容替换。")
                return
            }
            let flags = CGEventSource.flagsState(.combinedSessionState)
            readyChecks = target.isActive && flags.intersection(modifiers).isEmpty ? readyChecks + 1 : 0
            // Give AppKit time to return keyboard focus and the invoking shortcut time to release.
            if readyChecks >= 4 {
                if let menu, AXIsProcessTrusted(), ClipboardPasteMenu.isEnabled(menu) {
                    guard store.currentChangeCount == clipboardCount, target.isActive,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
                          !IsSecureEventInputEnabled() else {
                        failPaste(entryID, "目标输入位置或剪贴板已改变。")
                        return
                    }
                    // An AX timeout can occur after the action was sent. Never send a second paste in that case.
                    let result = AXUIElementPerformAction(menu, kAXPressAction as CFString)
                    if result == .success {
                        ClipboardPasteFeedback.play()
                    } else {
                        failPaste(entryID, result == .cannotComplete
                                  ? "原应用未确认结果，请查看粘贴位置后再决定是否重试。" : "原应用暂时无法执行粘贴。")
                    }
                } else if postPasteKeystroke(to: target, clipboardCount: clipboardCount) {
                    ClipboardPasteFeedback.play()
                } else {
                    failPaste(entryID, "原应用没有可用的粘贴操作。请确认光标在输入框内。")
                }
                return
            }
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        failPaste(entryID, "等待原应用恢复输入焦点超时。")
    }

    private func postPasteKeystroke(to target: NSRunningApplication, clipboardCount: Int) -> Bool {
        guard target.isActive, store.currentChangeCount == clipboardCount,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
              CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(target.processIdentifier)
        up.postToPid(target.processIdentifier)
        return true
    }

    private func failPaste(_ entryID: UUID, _ reason: String, needsPermission: Bool = false, needsImage: Bool = false) {
        pasteFailure = PasteFailure(entryID: entryID, reason: reason, needsPermission: needsPermission, needsImage: needsImage)
        guard let panel, !panel.isVisible else { return }
        // Reopen the same view and keep its source application and first responder for retry.
        isShowingPanel = true
        defer { isShowingPanel = false }
        panel.orderFrontRegardless()
        panel.makeKey()
        monitorOutsideClicks()
    }

    private func entry(for entryID: UUID) -> ClipboardEntry? {
        guard let entry = store.entries.first(where: { $0.id == entryID }) else {
            notice = "这条剪贴板记录已不存在。"
            return nil
        }
        return entry
    }

    /// Older versions saved a reference to each original file. Adopt those originals while
    /// they still exist, but never replace an attachment the user subsequently edited.
    private func migrateReferencedFiles() async {
        let files = store.entries.filter { $0.kind == .file && $0.inboxCaptureID != nil }
        for entry in files {
            guard let id = entry.inboxCaptureID,
                  let capture = inbox.records.first(where: { $0.id == id }),
                  capture.attachment == .files(entry.fileURLs),
                  savingEntries.insert(entry.id).inserted else { continue }
            do { try await adoptReferencedFiles(from: entry, in: id) }
            catch { /* A later explicit save can retry and shows the source error. */ }
            savingEntries.remove(entry.id)
        }
    }

    private func importFiles(_ files: [URL]) async throws -> RecordAttachmentPicker.Selection {
        let root = attachmentDirectory
        return try await Task.detached(priority: .utility) {
            try RecordAttachmentPicker.importFiles(files, addingTo: nil, directory: root)
        }.value
    }

    private func adoptReferencedFiles(from entry: ClipboardEntry, in captureID: UUID) async throws {
        let selection = try await importFiles(entry.fileURLs)
        guard var latest = inbox.records.first(where: { $0.id == captureID }),
              latest.attachment == .files(entry.fileURLs) else {
            selection.discard()
            return
        }
        latest.attachment = selection.attachment
        if !inbox.update(latest) {
            selection.discard()
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func isPathOnlyVideoCapture(_ capture: Capture, from entry: ClipboardEntry) -> Bool {
        guard entry.fileURLs.count == 1, let file = entry.fileURLs.first,
              file.isFileURL, AttachmentFileKind(file) == .video,
              capture.kind == .quote, capture.attachment == nil, capture.link == nil else { return false }
        let text = capture.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == file.path || text == file.absoluteString
    }

    private func pathOnlyVideoCapture(from entry: ClipboardEntry) -> Capture? {
        let matches = inbox.records.filter { isPathOnlyVideoCapture($0, from: entry) }
        return matches.count == 1 ? matches.first : nil
    }

    private func recoverVideo(from entry: ClipboardEntry, in capture: Capture, destination: CaptureCategory?) async throws -> Bool {
        notice = "正在补存视频…"
        let selection = try await importFiles(entry.fileURLs)
        guard var current = inbox.records.first(where: { $0.id == capture.id }),
              isPathOnlyVideoCapture(current, from: entry),
              store.entries.first(where: { $0.id == entry.id })?.inboxCaptureID == entry.inboxCaptureID,
              store.reserveInboxCapture(for: entry.id, replacing: true, reusing: capture.id) == capture.id else {
            selection.discard()
            notice = store.errorMessage ?? "记录已发生变化，请重新选择。"
            return false
        }
        current.attachment = selection.attachment
        current.text = selection.attachment.title
        current.kind = destination?.kind(for: current.text, hasAttachment: true) ?? .article
        guard inbox.update(current) else {
            selection.discard()
            notice = inbox.errorMessage ?? "视频附件保存失败。"
            return false
        }
        return finishSaving(entry.id, captureID: current.id, destination: nil)
    }

    func revealInInbox(_ entryID: UUID) {
        guard let entry = entry(for: entryID) else { return }
        guard let id = entry.inboxCaptureID, inbox.records.contains(where: { $0.id == id }) else {
            notice = "Dot清单 里的这条记录已不存在。"
            return
        }
        openInboxRecord?(id)
    }

    private func finishSaving(_ entryID: UUID, captureID: UUID, destination: CaptureCategory?) -> Bool {
        if let destination, !inbox.setCategory(destination, for: captureID) {
            notice = inbox.errorMessage ?? "存入失败，请重新选择这条记录。"
            return false
        }
        guard let record = inbox.records.first(where: { $0.id == captureID }) else {
            notice = "这条记录已移除，请重试。"
            return false
        }
        guard store.markInInbox(entryID) else {
            notice = "记录已存入 Dot清单，保存剪贴板关联时失败。请重试。"
            return false
        }
        let message = "已存入" + record.category.label
        notice = message
        savedNoticeTask?.cancel()
        savedNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self?.notice == message else { return }
            self?.notice = nil
        }
        return true
    }

    func addToInbox(_ entryID: UUID, destination: CaptureCategory? = nil) async -> Bool {
        notice = nil
        pasteFailure = nil
        store.clearError()
        guard let entry = entry(for: entryID) else { return false }
        // The same entry may be triggered from a menu, a drop, or while its legacy copy is migrating.
        guard savingEntries.insert(entryID).inserted else {
            notice = "正在保存这条记录的附件…"
            return false
        }
        defer { savingEntries.remove(entryID) }
        let existingCapture = entry.inboxCaptureID.flatMap { id in inbox.records.first { $0.id == id } }
        let text: String
        var attachment: CaptureAttachment?
        var imported: RecordAttachmentPicker.Selection?
        do {
            switch entry.kind {
            case .text, .link:
                if let existingCapture {
                    return finishSaving(entry.id, captureID: existingCapture.id, destination: destination)
                }
                text = entry.text ?? entry.linkURL?.absoluteString ?? ""
            case .file:
                if let candidate = existingCapture ?? pathOnlyVideoCapture(from: entry),
                   isPathOnlyVideoCapture(candidate, from: entry) {
                    return try await recoverVideo(from: entry, in: candidate, destination: destination)
                }
                if let existingCapture {
                    if existingCapture.attachment == .files(entry.fileURLs) {
                        try await adoptReferencedFiles(from: entry, in: existingCapture.id)
                    }
                    guard inbox.records.contains(where: { $0.id == existingCapture.id }) else { return false }
                    return finishSaving(entry.id, captureID: existingCapture.id, destination: destination)
                }
                text = entry.fileURLs.map(\.lastPathComponent).joined(separator: "、")
                notice = "正在保存附件…"
                do {
                    imported = try await importFiles(entry.fileURLs)
                } catch RecordAttachmentPicker.ImportError.unreadableImage {
                    guard entry.fileURLs.count == 1, let original = entry.fileURLs.first else {
                        throw RecordAttachmentPicker.ImportError.unreadableImage
                    }
                    let picker = NSOpenPanel()
                    picker.title = "允许读取这张图片"
                    picker.message = "请选中原图以添加到附件。取消会保留剪贴板记录。"
                    picker.prompt = "添加原图"
                    picker.directoryURL = original.deletingLastPathComponent()
                    picker.nameFieldStringValue = original.lastPathComponent
                    picker.allowedContentTypes = [.png]
                    guard await picker.begin() == .OK, let selected = picker.url,
                          selected.standardizedFileURL == original.standardizedFileURL else {
                        throw RecordAttachmentPicker.ImportError.unreadableImage
                    }
                    imported = try await importFiles([selected])
                }
                attachment = imported?.attachment
            case .image:
                if let existingCapture, let destination {
                    return finishSaving(entry.id, captureID: existingCapture.id, destination: destination)
                }
                guard let data = store.imageData(for: entry) else {
                    notice = "这条记录的图片无法读取。"
                    return false
                }
                if let existingCapture, let current = existingCapture.attachment,
                   await attachmentMatchesImage(current, data: data) {
                    return finishSaving(entry.id, captureID: existingCapture.id, destination: nil)
                }
                text = entry.detail.isEmpty ? "剪贴板图片" : "剪贴板图片（\(entry.detail)）"
                // Keep large originals in managed files so opening or changing another note
                // doesn't repeatedly base64-encode an entire large image in captures.json.
                let largePixelCount = (entry.imageInfo?.width ?? 0) > 24_000_000 / max(1, entry.imageInfo?.height ?? 1)
                if data.count > 8 * 1024 * 1024 || largePixelCount {
                    notice = "正在保存原图…"
                    let file = try ClipboardPreview.temporaryImageFile(data, type: entry.imageInfo?.pasteboardType)
                    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    imported = try await importFiles([file])
                    attachment = imported?.attachment
                } else {
                    attachment = .image(data)
                }
            }
        } catch {
            notice = "附件未存入 Dot清单。\(error.localizedDescription)"
            return false
        }

        // A file copy may have outlived the caller's clipboard entry or a linked record deletion.
        guard let latestEntry = store.entries.first(where: { $0.id == entryID }),
              latestEntry.inboxCaptureID == entry.inboxCaptureID,
              existingCapture == nil || inbox.records.contains(where: { $0.id == existingCapture?.id }) else {
            imported?.discard()
            notice = "记录已发生变化，请重新选择。"
            return false
        }
        let replacing = entry.inboxCaptureID.map(inbox.hasProcessed) ?? false
        guard let captureID = store.reserveInboxCapture(for: entry.id, replacing: replacing) else {
            imported?.discard()
            return false
        }
        let kind = destination?.kind(for: text, link: entry.linkURL, hasAttachment: attachment != nil)
        // Preserve Markdown, blank lines, and the position of embedded links
        // just as the inline editor does. Some apps supply a URL separately.
        var memo: String?
        if destination?.unified == .idea, attachment == nil {
            if let url = entry.linkURL?.absoluteString, !text.contains(url) {
                memo = text + "\n" + url
            } else {
                memo = text
            }
        }
        guard inbox.add(text, link: entry.linkURL, id: captureID, kindOverride: kind, attachment: attachment,
                        formattedBody: memo.flatMap(CaptureMarkdown.titleAndBody), quickMemoText: memo, origin: .macClipboard) != nil else {
            imported?.discard()
            notice = inbox.errorMessage ?? "记录保存失败"
            return false
        }
        return finishSaving(entry.id, captureID: captureID, destination: nil)
    }

    private func attachmentMatchesImage(_ attachment: CaptureAttachment, data: Data) async -> Bool {
        switch attachment {
        case .image(let bytes): return bytes == data
        case .files(let urls):
            guard urls.count == 1, let file = urls.first else { return false }
            return await Task.detached(priority: .utility) {
                guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size == data.count, let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
                return bytes == data
            }.value
        }
    }

    private func hidePanel() {
        if OutsideDismissPreview.shared.isPresented(over: panel) { OutsideDismissPreview.shared.dismiss() }
        let window = previousWindow
        let responder = previousResponder
        stopMonitoringOutsideClicks()
        panel?.orderOut(nil)
        if let window, window.isVisible, NSApp.isActive {
            window.makeKey()
            if let responder { window.makeFirstResponder(responder) }
        }
    }

    private func monitorOutsideClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissForInbox() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, let panel = self.panel, !OutsideDismissPreview.shared.isPresented(over: panel),
                   let clicked = event.window, clicked !== panel,
                   !(clicked is NSPanel), !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismissForInbox()
                }
            }
            return event
        }
    }

    private func stopMonitoringOutsideClicks() {
        if let outsideMouseMonitor { NSEvent.removeMonitor(outsideMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        outsideMouseMonitor = nil
        localMouseMonitor = nil
    }

    private func makePanel() -> ShelfPanel {
        let panel = ShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1_024, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.becomesKeyOnlyIfNeeded = false
        panel.title = "剪贴板历史"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ClipboardShelfContent(
            coordinator: self, store: store, onUse: use, onCopy: copy, onClose: close,
            onBlankClick: dismissForInbox
        ))
        self.panel = panel
        return panel
    }

    private func place(_ panel: ShelfPanel) {
        let point = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame else { return }
        scale = min(max(area.width / 1_024, 0.8), 1.6)
        let height = min(Self.panelHeight * scale, area.height)
        panel.setFrame(NSRect(x: area.minX, y: area.minY, width: area.width, height: height), display: true)
    }

    private final class ShelfPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
}

private struct ClipboardShelfContent: View {
    @ObservedObject var coordinator: ClipboardShelfController
    @ObservedObject var store: ClipboardStore
    let onUse: (UUID) -> Void
    let onCopy: (UUID) -> Void
    let onClose: () -> Void
    let onBlankClick: () -> Void

    var body: some View {
        ClipboardShelfView(
            store: store,
            openToken: coordinator.openToken,
            onUse: onUse,
            onCopy: onCopy,
            onClose: onClose,
            onBlankClick: onBlankClick,
            onAddToInbox: coordinator.addToInbox,
            onRevealInInbox: coordinator.revealInInbox,
            onRequestPasteAccess: coordinator.requestPasteAccess,
            onChooseOriginal: coordinator.chooseOriginal,
            onPreview: coordinator.preview,
            pasteFailure: coordinator.pasteFailure,
            notice: coordinator.notice,
            scale: coordinator.scale
        )
    }
}
