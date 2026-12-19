import Combine
import Foundation

enum Fixture {
    static let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let prefs = UserDefaults(suiteName: "test.suishou.voice." + base.lastPathComponent)!
    static var attempts: [UUID] = []
    static var fallbacks: [UUID] = []
    static var failing = Set<UUID>()
}
final class SimulatorStore {
    var records: [Capture] = []
    var deleted = Set<UUID>()
    struct Capture {
        let id: UUID
        let quickMemoText: String?
    }
    enum Kind { case inbox, thought }
    func hasProcessed(_ id: UUID) -> Bool { records.contains { $0.id == id } || deleted.contains(id) }
    enum Origin { case watchVoice }
    func add(
        _ text: String, id: UUID, capturedAt: Date, kindOverride: Kind, formattedBody: (String, String),
        quickMemoText: String, origin: Origin
    ) -> Capture? {
        precondition(kindOverride == .thought)
        guard !hasProcessed(id) else { preconditionFailure() }
        let c = Capture(id: id, quickMemoText: quickMemoText)
        records.append(c)
        return c
    }
}
typealias CaptureStore = SimulatorStore
class CaptureFolderSync {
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
    var isReachable = false
    var isWatchAppInstalled = true
    var receivedApplicationContext: [String: Any] = [:]
    var outstandingUserInfoTransfers = [WCSessionUserInfoTransfer]()
    var messages = [[String: Any]]()
    var updates = [WatchVoiceFeedback]()
    func activate() {}
    func updateApplicationContext(_ context: [String: Any]) throws {
        updates.append(WatchVoiceFeedback(metadata: context)!)
    }
    func transferUserInfo(_ payload: [String: Any]) {
        outstandingUserInfoTransfers.append(WCSessionUserInfoTransfer(payload))
    }
    func sendMessage(
        _ message: [String: Any], replyHandler: (([String: Any]) -> Void)?, errorHandler: ((Error) -> Void)?
    ) { messages.append(message) }
}
