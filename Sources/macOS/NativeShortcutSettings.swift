import AppKit
import Carbon
import SwiftUI

struct NativeShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let displayKey: String

    static let snipDefault = Self(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey), displayKey: "A")
    static let quickDefault = Self(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey), displayKey: "N")
    static let selectionDefault = Self(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), displayKey: "S")
    static let clipboardDefault = Self(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), displayKey: "V")

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + displayKey
    }

    func sharesKeys(with other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    init(keyCode: UInt32, modifiers: UInt32, displayKey: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayKey = displayKey
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .control, .option]).isEmpty,
              let character = event.charactersIgnoringModifiers?.uppercased(),
              character.range(of: "^[A-Z0-9]$", options: .regularExpression) != nil else { return nil }
        let modifiers = [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey),
                         (.shift, shiftKey), (.command, cmdKey)]
            .reduce(UInt32(0)) { bits, pair in flags.contains(pair.0) ? (bits | UInt32(pair.1)) : bits }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, displayKey: character)
    }

    var isReserved: Bool {
        modifiers == UInt32(cmdKey) && ["A", "C", "F", "H", "M", "N", "Q", "S", "V", "W", "X", "Z"].contains(displayKey)
    }
}

enum NativeShortcutAction: String, CaseIterable, Identifiable {
    case quick, clipboard, selection, snip

    var id: String { rawValue }
    var title: String {
        switch self {
        case .quick: "快速记录"
        case .clipboard: "剪贴板历史"
        case .selection: "划词到快速记录"
        case .snip: "截图与录屏"
        }
    }
    var fallback: NativeShortcut {
        switch self {
        case .quick: .quickDefault
        case .clipboard: .clipboardDefault
        case .selection: .selectionDefault
        case .snip: .snipDefault
        }
    }
    private var preferenceKey: String { "native.shortcut.\(rawValue)" }

    var saved: NativeShortcut {
        guard let data = UserDefaults.standard.data(forKey: preferenceKey) else { return fallback }
        return (try? JSONDecoder().decode(NativeShortcut.self, from: data)) ?? fallback
    }

    func persist(_ value: NativeShortcut) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: preferenceKey) }
    }
}

struct NativeShortcutSettingsView: View {
    @ObservedObject var quick: QuickCaptureController
    @ObservedObject var clipboard: ClipboardShelfController
    @ObservedObject var selection: SelectionCapture
    @ObservedObject private var snip = SnipController.shared
    @State private var recording: NativeShortcutAction?
    @State private var monitor: Any?
    @State private var message: String?

    private func state(_ action: NativeShortcutAction) -> (Bool, String) {
        switch action {
        case .quick: (quick.shortcutAvailable, quick.shortcutLabel)
        case .clipboard: (clipboard.shortcutAvailable, clipboard.shortcutLabel)
        case .selection: (selection.shortcutAvailable, selection.shortcutLabel)
        case .snip: (snip.available, snip.binding.label)
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(NativeShortcutAction.allCases) { action in
                    LabeledContent(action.title) {
                        let (available, label) = state(action)
                        HStack(spacing: 12) {
                            Text(available ? label : "未注册")
                                .font(.system(size: 13, design: available ? .monospaced : .default))
                                .foregroundStyle(available ? .primary : .secondary)
                                .padding(.horizontal, 7)
                                .frame(minWidth: 48, minHeight: 23)
                                .background(available ? Color.secondary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            Button(recording == action ? "按下组合键" : "修改") { beginRecording(action) }
                                .accessibilityLabel("修改\(action.title)快捷键")
                        }
                    }
                }
            } header: {
                Text("全局快捷键").font(.system(size: 17, weight: .semibold))
            } footer: {
                Text(message ?? "选中文字后按划词快捷键，编辑后点「确认保存」。首次使用需允许辅助功能，也可通过右键菜单里的「服务」打开。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .formStyle(.grouped)
        .onDisappear(perform: stopRecording)
    }

    private func beginRecording(_ action: NativeShortcutAction) {
        stopRecording()
        message = "按下新的组合键，Esc 取消。"
        recording = action
        let settingsWindow = NSApp.keyWindow?.windowNumber
        GlobalShortcut.recordingHandler = { id in
            guard NSApp.isActive, NSApp.keyWindow?.windowNumber == settingsWindow else { return false }
            switch id {
            case 1: apply(NativeShortcutAction.quick.saved, to: action)
            case 2: apply(NativeShortcutAction.clipboard.saved, to: action)
            case 3: apply(NativeShortcutAction.selection.saved, to: action)
            case 4: apply(NativeShortcutAction.snip.saved, to: action)
            default: return false
            }
            return true
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window?.windowNumber == settingsWindow else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                message = nil
                return nil
            }
            guard !event.isARepeat else { return nil }
            guard let candidate = NativeShortcut(event: event) else {
                message = "请搭配 ⌘、⌥ 或 ⌃，以及一个字母或数字。"
                return nil
            }
            apply(candidate, to: action)
            return nil
        }
    }

    private func apply(_ candidate: NativeShortcut, to action: NativeShortcutAction) {
        guard !candidate.isReserved, !NativeShortcutAction.allCases.contains(where: { $0 != action && candidate.sharesKeys(with: $0.saved) }) else {
            message = "这个组合键已用于编辑命令或 括号清单 的其他功能。"
            return
        }
        let applied = switch action {
        case .quick: quick.applyShortcut(candidate)
        case .clipboard: clipboard.applyShortcut(candidate)
        case .selection: selection.applyShortcut(candidate)
        case .snip: snip.register(candidate)
        }
        if applied {
            action.persist(candidate)
            stopRecording()
            message = "\(action.title)快捷键已更新。"
        } else {
            message = "这个组合键被系统或其他应用占用，请重试。"
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        GlobalShortcut.recordingHandler = nil
        monitor = nil
        recording = nil
    }
}
