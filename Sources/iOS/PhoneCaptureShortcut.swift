import AppIntents
import UIKit

extension CaptureStore {
    static let phoneInbox = CaptureStore()
}

struct PhoneCaptureShortcut: AppIntent {
    static var title: LocalizedStringResource = "快速收藏"
    static var description = IntentDescription("始终把最近的截图或剪贴板内容存入收藏。")
    // Reading another app's pasteboard and requesting photo access require foreground UI.
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    // Old personal shortcuts with a fixed source keep their behavior.
    @Parameter(title: "指定来源（可选）")
    var source: PhoneCaptureSource?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if BackTapTrial.shared.observe(nil) { return .result(dialog: "这是固定用途的指令，请改绑「括号清单」的轻点指令") }
        switch try await PhoneCaptureSource.capture(.collection, source: source, to: .phoneInbox) {
        case .saved: return .result(dialog: "已存入收藏")
        case .alreadySaved: return .result(dialog: "这条内容已收藏")
        case .noChange: return .result(dialog: "没有新的截图或复制内容")
        }
    }
}

struct PhoneTaskCaptureShortcut: AppIntent {
    static var title: LocalizedStringResource = "快速添加任务"
    static var description = IntentDescription("始终把最近的截图或剪贴板内容添加为任务。")
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "指定来源（可选）")
    var source: PhoneCaptureSource?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if BackTapTrial.shared.observe(nil) { return .result(dialog: "这是固定用途的指令，请改绑「括号清单」的轻点指令") }
        switch try await PhoneCaptureSource.capture(.task, source: source, to: .phoneInbox) {
        case .saved: return .result(dialog: "已添加任务")
        case .alreadySaved: return .result(dialog: "这条内容已添加为任务")
        case .noChange: return .result(dialog: "没有新的截图或复制内容")
        }
    }
}

struct PhoneAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NoteCaptureShortcut(), phrases: ["用\(.applicationName)记一笔"],
                    shortTitle: "快速笔记", systemImageName: "square.and.pencil")
        AppShortcut(
            intent: PhoneCaptureShortcut(),
            phrases: ["快速存入\(.applicationName)", "收藏到\(.applicationName)"],
            shortTitle: "快速收藏",
            systemImageName: "bookmark.fill"
        )
        AppShortcut(
            intent: PhoneTaskCaptureShortcut(),
            phrases: ["用\(.applicationName)快速添加任务"],
            shortTitle: "快速添加任务",
            systemImageName: "checkmark.circle"
        )
    }
}

// Keep the identifier for previously saved actions without advertising a
// second recording entry point alongside the in-app hold gesture.
struct VoiceCaptureShortcut: AppIntent {
    static var isDiscoverable: Bool { false }
    static var title: LocalizedStringResource = "开始录音"
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @MainActor func perform() async throws -> some IntentResult {
        try await PhoneEntryCommands.shared.invoke(.voice)
        return .result()
    }
}

struct NoteCaptureShortcut: AppIntent {
    static var title: LocalizedStringResource = "快速笔记"
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @MainActor func perform() async throws -> some IntentResult {
        try await PhoneEntryCommands.shared.invoke(.note)
        return .result()
    }
}

extension PhoneEntryCommands {
    func invoke(_ target: NevenCaptureTarget) async throws {
        switch target {
        case .note: pending = Request(target: .entry(.ideaUnsorted)); return
        case .voice: pending = Request(target: .voice); return
        case .clipboard: break
        }
        switch try await PhoneCaptureSource.capture(.collection, source: .clipboard, to: .phoneInbox) {
        case .saved:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            result = "剪贴板内容已收藏"
        case .alreadySaved: result = "这条内容已收藏"
        case .noChange: result = "没有新的复制内容"
        }
    }
}

// Stable identifiers in the signed templates. The system bindings never have
// to change when the user switches the two destinations.
struct DoubleBackTapIntent: AppIntent {
    static var title: LocalizedStringResource = "轻点两下"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = try await BackTapGesture.double.runCapture()
        return .result(dialog: reply)
    }
}

struct TripleBackTapIntent: AppIntent {
    static var title: LocalizedStringResource = "轻点三下"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = try await BackTapGesture.triple.runCapture()
        return .result(dialog: reply)
    }
}

private extension BackTapGesture {
    @MainActor func runCapture() async throws -> IntentDialog {
        let target = destination(swapped: UserDefaults.standard.bool(forKey: Self.swapKey))
        if BackTapTrial.shared.observe(self) {
            return target == .collection ? "测试收到，指向收藏" : "测试收到，指向任务"
        }
        switch try await PhoneCaptureSource.capture(target, to: .phoneInbox) {
        case .saved: return target == .collection ? "已存入收藏" : "已添加任务"
        case .alreadySaved: return target == .collection ? "这条内容已收藏" : "这条内容已添加为任务"
        case .noChange: return "没有新的截图或复制内容"
        }
    }
}
