import ActivityKit
import AppIntents
import Foundation

// A transient event is separate from the long-lived Today activity. Only
// presentation strings and an opaque, single-use token leave the app.
struct IslandNoticeAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        let title: String
        let symbol: String
        let actions: [String]
    }
    let token: String
}

struct IslandActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "执行灵动岛操作"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "提示") var token: String
    @Parameter(title: "操作") var index: Int

    init() {}

    init(token: String, index: Int) {
        self.token = token
        self.index = index
    }

    // LiveActivityIntent runs in the application process. A stale widget cannot
    // recover an action after a relaunch or dispatch to a different selection.
    @MainActor static var handler: ((String, Int) -> Void)?

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.handler?(token, index)
        return .result()
    }
}

// Only display data crosses the process boundary. Never place a Capture, its
// body, or any file URLs in an activity (the total payload is limited to 4 KB).
struct TodayAttributes: ActivityAttributes {
    struct Item: Codable, Hashable, Sendable {
        static let overdueLabel = "已过期"
        let title: String
        let time: String
        var id: UUID?
        var revision: Date?
        var deadline: Date?

        var token: String {
            guard let id, let revision else { return "" }
            return id.uuidString + "/" + String(revision.timeIntervalSinceReferenceDate.bitPattern)
        }
    }

    struct ContentState: Codable, Hashable, Sendable {
        let items: [Item]
        let count: Int
        var index: Int
        var start: Date
        let showTitles: Bool

        var current: Item? {
            guard showTitles, items.indices.contains(index) else { return nil }
            return items[index]
        }
    }

    let day: Date
    let expires: Date
    var countdown: Bool?
}

enum TodayCommand: String, AppEnum {
    case next, complete, later
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "待办操作"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "下一条", .complete: "完成", .later: "稍后 10 分钟"
    ]
}

struct TodayTaskIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "处理当前待办"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "活动") var activityID: String
    @Parameter(title: "当前条目") var token: String
    @Parameter(title: "操作") var command: TodayCommand
    init() {}
    init(_ command: TodayCommand, activity: String, token: String) {
        self.command = command
        self.activityID = activity
        self.token = token
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if NEVEN_PHONE
        try await PhoneTodayActivity.shared.perform(command, activityID: activityID, token: token, store: .phoneInbox)
        #endif
        return .result()
    }
}

enum NevenCaptureTarget: String, AppEnum {
    case note, voice, clipboard
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "快速录入"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .note: "快速笔记", .voice: "开始录音", .clipboard: "收集剪贴板"
    ]
}

// Only an explicit, authenticated system action can request recording or
// clipboard access. Public URLs never invoke either operation.
struct OpenCaptureIntent: OpenIntent {
    static var title: LocalizedStringResource = "打开快速录入"
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "录入方式") var target: NevenCaptureTarget
    init() {}
    init(_ item: NevenCaptureTarget) { target = item }
    @MainActor func perform() async throws -> some IntentResult {
        #if NEVEN_PHONE
        try await PhoneEntryCommands.shared.invoke(target)
        #endif
        return .result()
    }
}

struct SessionAttributes: ActivityAttributes {
    enum Kind: String, Codable { case voice, watch, insights }
    enum Phase: String, Codable { case recording, paused, working, saved, failed }
    struct ContentState: Codable, Hashable, Sendable {
        var phase: Phase
        var label: String
        var started: Date?
        var seconds: Int = 0
    }
    let token: String
    let kind: Kind
}

struct RecordingControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "控制当前录音"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "录音标识") var token: String
    @Parameter(title: "结束") var stop: Bool
    @Parameter(title: "从暂停继续") var resume: Bool
    init() {}
    init(token: String, stop: Bool, resume: Bool) {
        self.token = token
        self.stop = stop
        self.resume = resume
    }
    @MainActor func perform() async throws -> some IntentResult {
        #if NEVEN_PHONE
        try await PhoneLiveSession.recordingAction(token: token, stop: stop, resume: resume)
        #endif
        return .result()
    }
}

// No content, diary text or audio in the lock-screen payload.
struct WatchRecordingAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable, Sendable { case recording, marked, paused }
    struct ContentState: Codable, Hashable, Sendable {
        var phase: Phase
        var updated: Date
        var seconds: Int
        var controlsAvailable: Bool
        var markID: UUID?
    }
    let session: UUID
}

struct DayControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "控制手表全天录音"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "录音标识") var token: String
    @Parameter(title: "操作") var action: String
    @Parameter(title: "单条录音") var mark: String
    init() {}
    init(session: UUID, action: String, mark: UUID? = nil) {
        self.token = session.uuidString
        self.action = action
        self.mark = mark?.uuidString ?? ""
    }
    @MainActor func perform() async throws -> some IntentResult {
        #if NEVEN_PHONE
        try await PhoneRecordingActivity.shared.perform(token: token, action: action, mark: mark)
        #endif
        return .result()
    }
}
