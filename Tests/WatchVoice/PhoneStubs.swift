import Combine
import Foundation

enum Fixture {
    static let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let prefs = UserDefaults(suiteName: "test.suishou.voice." + base.lastPathComponent)!
    static var queueScans = 0
    static var refuseDelete: UUID?
    static var blank = Set<UUID>()
    static var whileRecognizing: (@MainActor (UUID) -> Void)?
    static var attempts: [UUID] = []
    static var fallbacks: [UUID] = []
    static var failing = Set<UUID>()
    static var transcripts: [UUID: String] = [:]
    static var uploads = 0
    static var rejectSegment = false
    @MainActor static func transcribeSegment(_ config: CaptureModelConfig, pcm16: Data, startedAt: Date) async throws -> String {
        uploads += 1
        precondition(abs(pcm16.count - 32000) < 2048)
        if rejectSegment { throw URLError(.timedOut) }
        return "今天确认了蓝色按钮的用途。"
    }
}
class FixtureSync {
    var diaryScope: String? = "synthetic"
    var browseCatalog: CaptureBrowseCatalog?
    var failDiaryWrite = false
    var lines = [CaptureBrowseCatalog.DiaryAddition]()
    func appendDiaryBatch(_ batch: [CaptureBrowseCatalog.DiaryAddition]) throws {
        if failDiaryWrite { throw CocoaError(.fileWriteNoPermission) }
        for line in batch where !lines.contains(where: { $0.id == line.id }) { lines.append(line) }
    }
    var requests = 0
    func syncNow() { requests += 1 }
}
typealias UIBackgroundTaskIdentifier = Int
extension Int { static let invalid = 0 }
@MainActor class UIApplication {
    static let shared = UIApplication()
    var applicationState: State = .active
    var backgroundRefreshStatus: State = .on
    enum State: Int { case on, active }
    var assertions = 0
    func beginBackgroundTask(withName: String, expirationHandler: @escaping () -> Void) -> Int {
        assertions += 1
        return 1
    }
    func endBackgroundTask(_ id: Int) { assertions -= 1 }
}
class BGTaskScheduler {
    static let shared = BGTaskScheduler()
    func register(forTaskWithIdentifier: String, using: DispatchQueue, launchHandler: @escaping (BGTask) -> Void) {
    }
    func cancel(taskRequestWithIdentifier: String) {}
    func submit(_ req: BGProcessingTaskRequest) throws {}
}
class BGTask {
    var expirationHandler: (() -> Void)?
    func setTaskCompleted(success: Bool) {}
}
class BGProcessingTaskRequest {
    var earliestBeginDate: Date?
    init(identifier: String) {}
}
enum WCSessionActivationState: Int { case activated, inactive }
protocol WCSessionDelegate: AnyObject {}
class WCSessionUserInfoTransfer {
    let userInfo: [String: Any]
    init(_ userInfo: [String: Any]) { self.userInfo = userInfo }
}
class WCSessionFile {
    var fileURL: URL!
    var metadata: [String: Any]?
}
class WCSession {
    static let `default` = WCSession()
    static func isSupported() -> Bool { true }
    weak var delegate: WCSessionDelegate?
    var activationState: WCSessionActivationState = .activated
    var isPaired = true
    var isReachable = false
    var isWatchAppInstalled = true
    var receivedApplicationContext: [String: Any] = [:]
    var outstandingUserInfoTransfers = [WCSessionUserInfoTransfer]()
    var messages = [[String: Any]]()
    var updates = [WatchVoiceFeedback]()
    var applicationContext: [String: Any] = [:]
    func activate() {}
    func updateApplicationContext(_ context: [String: Any]) throws {
        applicationContext = context
        updates.append(WatchVoiceFeedback(metadata: context)!)
    }
    func transferUserInfo(_ payload: [String: Any]) {
        outstandingUserInfoTransfers.append(WCSessionUserInfoTransfer(payload))
    }
    func sendMessage(
        _ message: [String: Any], replyHandler: (([String: Any]) -> Void)?, errorHandler: ((Error) -> Void)?
    ) { messages.append(message) }
}
