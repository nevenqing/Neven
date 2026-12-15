import AppIntents
import UIKit

extension CaptureStore {
    static let phoneInbox = CaptureStore()
}

struct PhoneCaptureShortcut: AppIntent {
    static var title: LocalizedStringResource = "存入 Neven"
    static var description = IntentDescription("自动识别最近的截图或复制内容，并保存到 iPhone 上的 Neven。")
    // Reading another app's pasteboard and requesting photo access require foreground UI.
    static var openAppWhenRun: Bool = true

    // Old personal shortcuts with a fixed source keep their behavior.
    @Parameter(title: "指定来源（可选）")
    var source: PhoneCaptureSource?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result: PhoneCaptureSource?
        if let source {
            try await source.save(to: .phoneInbox)
            result = source
        } else {
            result = try await PhoneCaptureSource.saveAutomatically(to: .phoneInbox)
        }
        switch result {
        case .screenshot: return .result(dialog: "截图已存入 Neven")
        case .clipboard: return .result(dialog: "剪贴板内容已存入 Neven")
        case nil: return .result(dialog: "没有新的截图或复制内容")
        }
    }
}

struct PhoneAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: VoiceCaptureShortcut(), phrases: ["用\(.applicationName)录音"],
                    shortTitle: "开始录音", systemImageName: "mic.fill")
        AppShortcut(intent: NoteCaptureShortcut(), phrases: ["用\(.applicationName)记一笔"],
                    shortTitle: "快速笔记", systemImageName: "square.and.pencil")
        AppShortcut(
            intent: PhoneCaptureShortcut(),
            phrases: ["快速存入\(.applicationName)"],
            shortTitle: "Neven 快速收集",
            systemImageName: "tray.and.arrow.down"
        )
    }
}

struct VoiceCaptureShortcut: AppIntent {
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

@MainActor
final class PhoneEntryCommands: ObservableObject {
    static let shared = PhoneEntryCommands()
    struct Request {
        let id = UUID()
        let target: NevenCaptureTarget
        let issued = Date()
    }
    @Published var pending: Request?
    @Published var result: String?
    private var collecting = false

    func invoke(_ target: NevenCaptureTarget) async throws {
        guard target == .clipboard else {
            pending = Request(target: target)
            return
        }
        guard !collecting else { return }
        collecting = true
        defer { collecting = false }
        for _ in 0..<40 where UIApplication.shared.applicationState != .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard UIApplication.shared.applicationState == .active else { throw CocoaError(.userCancelled) }
        try await PhoneCaptureSource.clipboard.save(to: .phoneInbox)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        result = "剪贴板内容已保存"
    }
}
