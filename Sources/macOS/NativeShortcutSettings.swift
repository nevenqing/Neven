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

    var label: String { Self.symbols(modifiers) + displayKey }

    static func symbols(_ modifiers: UInt32) -> String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined()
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
        self.init(keyCode: UInt32(event.keyCode), modifiers: Self.modifierBits(flags), displayKey: character)
    }

    static func modifierBits(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey),
         (.shift, shiftKey), (.command, cmdKey)]
            .reduce(UInt32(0)) { bits, pair in flags.contains(pair.0) ? (bits | UInt32(pair.1)) : bits }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var recording: NativeShortcutAction?
    @State private var monitor: Any?
    @State private var editingWindow: Int?
    @State private var message: String?
    @State private var held = ""
    @State private var hovered: NativeShortcutAction?
    @State private var playback: Playback?
    @State private var canReadSelection = false
    @State private var canCaptureScreen = false

    // One finite timeline, shared by the preview and keycaps in the active row.
    private struct Playback: Equatable {
        let action: NativeShortcutAction
        var video = false
        let start = Date()
    }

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
                    row(action)
                }
            } header: {
                HStack {
                    Text("全局快捷键")
                    Spacer()
                    Text(reduceMotion ? "点按右侧按键修改" : "悬停查看演示，点按右侧按键修改")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            ClipboardHistorySettings(store: clipboard.clipboardStore)
        }
        .formStyle(.grouped)
        .onChange(of: activeState, initial: true) { _, state in
            guard state != .inactive else { reset(); return }
            // Preflight only. A preview must never request permission.
            canReadSelection = AXIsProcessTrusted()
            canCaptureScreen = CGPreflightScreenCaptureAccess()
            if playback == nil { play(.quick) }
        }
        .task(id: hovered) {
            guard let hovered, playback?.action != hovered else { return }
            // Don't flash intermediate demos when crossing several rows.
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            if playback?.action != hovered { play(hovered) }
        }
        .task(id: playback) {
            guard let current = playback else { return }
            let length = ShortcutFrame.still(current.action).duration
            do {
                try await Task.sleep(for: .seconds(length))
                guard current == playback else { return }
                if hovered == current.action {
                    play(current.action, video: current.action == .snip && !current.video)
                } else {
                    playback = nil
                }
            } catch { return }
        }
        .onChange(of: reduceMotion) { if reduceMotion { playback = nil } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow)?.windowNumber == editingWindow { stopRecording() }
        }
        .onDisappear(perform: reset)
    }

    private func play(_ action: NativeShortcutAction, video: Bool = false) {
        guard !reduceMotion, activeState != .inactive, recording == nil else { return }
        playback = Playback(action: action, video: video)
    }

    private func reset() {
        playback = nil
        hovered = nil
        stopRecording()
    }

    private func row(_ action: NativeShortcutAction) -> some View {
        let (available, binding) = state(action)
        let editing = recording == action
        let current = playback?.action == action ? playback : nil
        let shortcut = available ? binding : action.saved.label
        let hint: String? = switch action {
        case .selection where !canReadSelection: "跨应用划词需允许辅助功能"
        case .snip where !canCaptureScreen: "首次使用需允许屏幕录制"
        default: nil
        }
        return TimelineView(.animation(minimumInterval: 1.0 / 60, paused: current == nil)) { context in
            let frame = current.map {
                ShortcutFrame(action: action, elapsed: context.date.timeIntervalSince($0.start), video: $0.video)
            } ?? .still(action)
            HStack(spacing: 14) {
                if reduceMotion {
                    ShortcutPreview(frame: frame)
                } else {
                    Button {
                        if recording != nil { stopRecording() }
                        play(action, video: action == .snip && current?.video == false && frame.time > 0.75)
                    } label: {
                        ShortcutPreview(frame: frame)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重播\(action.title)演示")
                    .accessibilityIdentifier("shortcutPreview-" + action.rawValue)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(action.title).font(.system(size: 14, weight: .medium))
                    if editing {
                        Text(message ?? "按 Esc 取消修改")
                            .foregroundStyle(message == nil ? SuishouTheme.accent : SuishouTheme.overdue)
                    } else {
                        Text(action.explanation).foregroundStyle(.secondary)
                        if !available {
                            Text("快捷键不可用，点按右侧更换").foregroundStyle(SuishouTheme.overdue)
                        } else if let hint {
                            Text(hint).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                Button {
                    if editing { stopRecording() } else { beginRecording(action) }
                } label: {
                    ShortcutKeys(frame: frame, label: shortcut, recording: editing, held: held)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("修改\(action.title)快捷键")
                .accessibilityValue(editing ? message ?? "等待按键，Esc 取消" : shortcut)
                .accessibilityIdentifier("shortcutEdit-" + action.rawValue)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .onHover { inside in
            if inside {
                hovered = action
                if playback?.action != action { playback = nil }
            } else if hovered == action {
                hovered = nil
                playback = nil
            }
        }
    }

    private func beginRecording(_ action: NativeShortcutAction) {
        stopRecording()
        playback = nil
        recording = action
        guard let settingsWindow = NSApp.keyWindow?.windowNumber else { stopRecording(); return }
        editingWindow = settingsWindow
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard event.window?.windowNumber == settingsWindow else { return event }
            if event.type == .flagsChanged {
                held = NativeShortcut.symbols(NativeShortcut.modifierBits(event.modifierFlags))
                return event
            }
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            guard !event.isARepeat else { return nil }
            guard let candidate = NativeShortcut(event: event) else {
                message = "请用 ⌘、⌥ 或 ⌃ 搭配字母或数字"
                return nil
            }
            apply(candidate, to: action)
            return nil
        }
    }

    private func apply(_ candidate: NativeShortcut, to action: NativeShortcutAction) {
        guard !candidate.isReserved else {
            message = "已用于常用编辑命令，请换一组"
            return
        }
        if let other = NativeShortcutAction.allCases.first(where: { other in
            guard other != action else { return false }
            let (active, label) = state(other)
            return (active && label == candidate.label) || candidate.sharesKeys(with: other.saved)
        }) {
            message = "「\(other.title)」已使用这组按键"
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
            play(action)
        } else {
            message = "系统或其他应用已占用，请换一组"
        }
    }

    private func stopRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        GlobalShortcut.recordingHandler = nil
        monitor = nil
        editingWindow = nil
        recording = nil
        message = nil
        held = ""
    }
}

private extension NativeShortcutAction {
    var explanation: String {
        switch self {
        case .quick: "随时新建笔记、任务或收藏"
        case .clipboard: "找回复制过的内容，点一下粘贴"
        case .selection: "选中文字，编辑后再确认保存"
        case .snip: "框选屏幕，标注截图或录制视频"
        }
    }
}

private struct ShortcutKeys: View {
    let frame: ShortcutFrame
    let label: String
    let recording: Bool
    let held: String
    @State private var hover = false

    var body: some View {
        let keys = Array(recording ? held : label)
        HStack(spacing: 4) {
            if recording && keys.isEmpty {
                Text("按下新组合键").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SuishouTheme.accent).padding(.horizontal, 9)
            } else {
                ForEach(keys.indices, id: \.self) { index in
                    let depth = recording ? 1 : frame.depth(at: index, count: keys.count)
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    Text(String(keys[index]))
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(depth > 0.45 ? Color.white : SuishouTheme.ink)
                        .frame(width: 25, height: 24)
                        .background {
                            shape.fill(SuishouTheme.ink.opacity(0.17))
                                .offset(y: 1.6 * (1 - depth))
                            shape.fill(SuishouTheme.panel)
                                .overlay(shape.fill(Color.accentColor.opacity(depth)))
                                .overlay(shape.strokeBorder(SuishouTheme.ink.opacity(0.14), lineWidth: 0.7))
                        }
                        .scaleEffect(1 - depth * 0.045)
                        .offset(y: 1.6 * depth)
                }
            }
        }
        .frame(minWidth: recording ? 86 : nil, minHeight: 34)
        .padding(.horizontal, 5)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(recording ? 0.11 : hover ? 0.065 : 0))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor.opacity(recording ? 0.85 : hover ? 0.42 : 0))
                }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
