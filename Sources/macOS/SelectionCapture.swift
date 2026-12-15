import AppKit
import ApplicationServices
import SwiftUI

struct SelectedPassage: Equatable, Sendable {
    let text: String
    let application: String?
    let link: URL?

    init?(_ raw: String, application: String?, url: URL?) {
        let selected = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return nil }
        self.text = selected
        self.application = application
        if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           url.host != nil, url.user == nil, url.password == nil {
            link = url
        } else {
            link = nil
        }
    }

    @MainActor func save(to store: CaptureStore) -> Bool {
        var memo = text
        if let application, !application.isEmpty { memo += "\n\n来自 " + application }
        if let link, !text.contains(link.absoluteString) { memo += "\n" + link.absoluteString }
        let parts = memo.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return store.add(text, link: link, kindOverride: .inbox, inferDueDate: false,
                         formattedBody: (String(parts[0]), String(parts.dropFirst().first ?? "")),
                         quickMemoText: memo, origin: .macSelection) != nil
    }

    // Only ask the focused control for its selection. Never issue Copy or read the general pasteboard.
    static func read(pid: pid_t, name: String?) -> SelectedPassage? {
        func value<T>(_ node: AXUIElement, _ key: String) -> T? {
            AXUIElementSetMessagingTimeout(node, 0.15)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &v) == .success else { return nil }
            return v as? T
        }
        func documentURL(_ node: AXUIElement, _ key: String) -> URL? {
            if let v: AnyObject = value(node, key) {
                return (v as? URL) ?? (v as? String).flatMap(URL.init(string:))
            }
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        guard var node: AXUIElement = value(app, kAXFocusedUIElementAttribute) else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.75
        var captured: String?
        var source: URL?
        for _ in 0..<10 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            var owner: pid_t = 0
            guard AXUIElementGetPid(node, &owner) == .success, owner == pid else { break }
            let role: String? = value(node, kAXRoleAttribute)
            let subrole: String? = value(node, kAXSubroleAttribute)
            if subrole == kAXSecureTextFieldSubrole { return nil }
            if captured == nil {
                if let selected: String = value(node, kAXSelectedTextAttribute), !selected.isEmpty {
                    captured = selected
                } else if let range: AXValue = value(node, kAXSelectedTextRangeAttribute),
                          AXValueGetType(range) == .cfRange {
                    var span = CFRange()
                    var snippet: CFTypeRef?
                    if AXValueGetValue(range, .cfRange, &span), span.length > 0,
                       AXUIElementCopyParameterizedAttributeValue(node, kAXStringForRangeParameterizedAttribute as CFString,
                                                                  range, &snippet) == .success {
                        captured = snippet as? String
                    }
                }
            }
            if role == "AXWebArea" { source = documentURL(node, kAXURLAttribute) }
            if role == kAXWindowRole || source != nil { break }
            guard let parent: AXUIElement = value(node, kAXParentAttribute) else { break }
            node = parent
        }
        guard let captured else { return nil }
        if source == nil, let window: AXUIElement = value(app, kAXFocusedWindowAttribute) {
            source = documentURL(window, kAXDocumentAttribute)
        }
        return SelectedPassage(captured, application: name, url: source)
    }
}

@MainActor
final class SelectionCapture: NSObject, ObservableObject {
    @Published private(set) var shortcutAvailable = false
    @Published private(set) var shortcutLabel = NativeShortcut.selectionDefault.label
    private var binding = NativeShortcut.selectionDefault
    private var shortcut: GlobalShortcut?
    private let store: CaptureStore
    private var reading = false
    private var toast: NSPanel?
    private var timeout: Task<Void, Never>?
    init(store: CaptureStore) { self.store = store }

    func start() {
        NSApp.servicesProvider = self
        if shortcut == nil { _ = applyShortcut(NativeShortcutAction.selection.saved) }
    }

    func applyShortcut(_ candidate: NativeShortcut) -> Bool {
        if shortcutAvailable && candidate == binding { return true }
        func register(_ v: NativeShortcut) -> GlobalShortcut {
            GlobalShortcut(keyCode: v.keyCode, modifiers: v.modifiers, identifier: 3) { [weak self] in self?.collect() }
        }
        let old = shortcut
        old?.unregister()
        let new = register(candidate)
        if new.isRegistered {
            shortcut = new
            binding = candidate
            shortcutLabel = candidate.label
            shortcutAvailable = true
            return true
        }
        shortcut = old == nil ? nil : register(binding)
        shortcutAvailable = shortcut?.isRegistered == true
        return false
    }

    @objc(captureSelection:userData:error:)
    func captureSelection(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let front = NSWorkspace.shared.frontmostApplication
        let name = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.localizedName
        let source = pasteboard.string(forType: .URL).flatMap(URL.init(string:))
        guard let s = pasteboard.string(forType: .string),
              let passage = SelectedPassage(s, application: name, url: source) else {
            error.pointee = "请先选中一段文字。"
            return
        }
        guard passage.save(to: store) else { error.pointee = "未能保存选中文字。"; return }
        notify("已存入笔记")
    }

    private func collect() {
        guard !reading, let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let name = app.localizedName
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let view = NSApp.keyWindow?.firstResponder as? NSTextView,
                  !(view.delegate is NSSecureTextField), !(view.superview is NSSecureTextField),
                  view.selectedRange().length > 0 else { notify("请先选中文字", success: false); return }
            let selected = (view.string as NSString).substring(with: view.selectedRange())
            finish(SelectedPassage(selected, application: name, url: nil))
            return
        }
        guard AXIsProcessTrusted() else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
            notify("请允许辅助功能，或右键选中文字使用「服务」", success: false)
            return
        }
        reading = true
        Task {
            defer { reading = false }
            let passage = await Task.detached(priority: .userInitiated) {
                SelectedPassage.read(pid: pid, name: name)
            }.value
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            finish(passage)
        }
    }

    private func finish(_ passage: SelectedPassage?) {
        guard let passage else { notify("未读到选区，可右键选择「服务 → 存入 Neven」", success: false); return }
        if passage.save(to: store) { notify("已存入笔记") }
        else { notify("保存失败，请稍后重试", success: false) }
    }

    private func notify(_ title: String, success: Bool = true) {
        timeout?.cancel()
        toast?.orderOut(nil)
        guard let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else {return}
        let view = NSHostingView(rootView: Label(title, systemImage: success ? "checkmark.circle.fill" : "info.circle")
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).padding(.vertical, 11)
            .background(.regularMaterial, in: Capsule()).fixedSize())
        let size = view.fittingSize
        let panel = NSPanel(contentRect: NSRect(x: frame.midX - size.width/2, y: frame.minY + 56,
                                                 width: size.width, height: size.height),
                            styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.contentView = view
        toast = panel
        panel.orderFrontRegardless()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(success ? 1250 : 3400)) } catch { return }
            self?.toast?.orderOut(nil)
            self?.toast = nil
        }
    }
}
