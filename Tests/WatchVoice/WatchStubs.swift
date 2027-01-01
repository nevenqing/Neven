import Darwin
import Foundation

enum Fixture {
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("data-" + UUID().uuidString, isDirectory: true)
    static var queueScans = 0
    static var probes = 0
    static var inaccessible: UUID?
    static var unreadable: UUID?
    static var undecodable: UUID?
    static var scheduledRefreshes = 0
    static var audioReads = 0
    static func probe(_ url: URL, id: UUID) -> Int32 {
        probes += 1
        if id == inaccessible { errno = EACCES; return -1 }
        return access(url.path, F_OK)
    }
    static var microphone = true
    static var mayRecord = true
    static var refuseDelete: UUID?
    static var db: Float = -23
    static var sessionActive = false
    static var onActivation: (() -> Void)?
    static var lastAudio: WatchDayStream?
}

let AVAudioSessionInterruptionTypeKey = "interruption"
let kAudioFormatMPEG4AAC = 0
struct AVAudioApplication {
    enum Permission { case granted, denied, undetermined }
    static let shared = Self()
    static var firstRequest = false
    static var prompts = 0
    var recordPermission: Permission {
        Self.firstRequest ? .undetermined : Fixture.microphone ? .granted : .denied
    }
    static func requestRecordPermission() async -> Bool {
        prompts += 1
        firstRequest = false
        return Fixture.microphone
    }
}
struct AVAudioSession {
    enum Category { case record }
    enum Mode { case `default` }
    enum InterruptionType: UInt { case began }
    static func sharedInstance() -> Self { Self() }
    static let interruptionNotification = Notification.Name("fixture")
    func setCategory(_ category: Category, mode: Mode) throws {}
    func setAllowHapticsAndSystemSoundsDuringRecording(_ enabled: Bool) throws {}
    func setActive(_ active: Bool) throws {
        if active { Fixture.onActivation?() }
        Fixture.sessionActive = active
    }
}
final class AVAudioPCMBuffer {
    var frameLength = 0
    init?(pcmFormat: Int, frameCapacity: Int) {}
}
struct AVAudioFile {
    let processingFormat = 1
    let id: UUID
    let length: Int
    init(forReading url: URL) throws {
        Fixture.audioReads += 1
        id = UUID(uuidString: url.deletingLastPathComponent().lastPathComponent)!
        if id == Fixture.unreadable { throw CocoaError(.fileReadNoPermission) }
        length = try Data(contentsOf: url).count
    }
    func read(into buffer: AVAudioPCMBuffer) throws {
        if id == Fixture.undecodable { throw CocoaError(.fileReadCorruptFile) }
        buffer.frameLength = min(length, 1024)
    }
}
final class WKInterfaceDevice {
    var isBatteryMonitoringEnabled = false
    let batteryLevel: Float = 1
    enum Feedback { case start, stop, click, directionUp, directionDown, success, failure, retry, notification }
    static func current() -> Self { Self() }
    func play(_ event: Feedback) {}
}
struct WKApplication {
    enum Mode { case active, background }
    static var mode = Mode.active
    var applicationState: Mode { Self.mode }
    static func shared() -> Self { Self() }
    func scheduleBackgroundRefresh(
        withPreferredDate: Date, userInfo: [String: Any]?, completion: @escaping (Error?) -> Void
    ) { Fixture.scheduledRefreshes += 1 }
}
protocol WCSessionDelegate: AnyObject {}
enum WCSessionActivationState: Int { case activated, inactive }
final class WCSessionFileTransfer {
    struct File { let metadata: [String: Any] }
    let file: File
    var userInfo: [String: Any] { file.metadata }
    var cancelled = false
    init(_ metadata: [String: Any]) { file = File(metadata: metadata) }
    func cancel() { cancelled = true }
}
final class WCSession {
    static let `default` = WCSession()
    weak var delegate: WCSessionDelegate?
    var isReachable = true, isCompanionAppInstalled = true, hasContentPending = false
    var activationState = WCSessionActivationState.activated
    var failInteractive = false
    var receivedApplicationContext: [String: Any] = [:]
    var updates: [[String: Any]] = []
    var applicationContext: [String: Any] { updates.last ?? [:] }
    var messages: [[String: Any]] = []
    var sent: [UUID] { messages.compactMap { WatchVoiceRecording(metadata: $0)?.id } }
    var sends: Int {
        messages.count + outstandingFileTransfers.count + outstandingUserInfoTransfers.count + updates.count
    }
    func updateApplicationContext(_ payload: [String: Any]) throws { updates.append(payload) }
    var reply: [String: Any]?
    var outstandingFileTransfers = [WCSessionFileTransfer]()
    var outstandingUserInfoTransfers = [WCSessionFileTransfer]()
    var transferred: Set<UUID> {
        Set(
            sent
                + (outstandingFileTransfers + outstandingUserInfoTransfers).compactMap {
                    WatchVoiceRecording(metadata: $0.userInfo)?.id
                })
    }
    func activate() {}
    func transferFile(_ url: URL, metadata: [String: Any]) {
        precondition(FileManager.default.fileExists(atPath: url.path))
        outstandingFileTransfers.append(WCSessionFileTransfer(metadata))
    }
    func transferUserInfo(_ payload: [String: Any]) {
        outstandingUserInfoTransfers.append(WCSessionFileTransfer(payload))
    }
    func sendMessage(
        _ payload: [String: Any], replyHandler: (([String: Any]) -> Void)?, errorHandler: @escaping (Error) -> Void
    ) {
        messages.append(payload)
        if failInteractive {
            errorHandler(CocoaError(.fileWriteUnknown))
        } else if let reply {
            replyHandler?(reply)
        }
    }
}

final class WatchDayStream {
    var previewEnd = Date.distantPast
    var sink: DaySegmentWriter.Preview?
    func preview(until: Date, send: DaySegmentWriter.Preview?) {
        previewEnd = until
        sink = send
    }
    static var starts = 0
    static var stops = 0
    static var marks: [UUID?] = []
    private let spool: WatchVoiceSpool
    private let ready: @Sendable (WatchVoiceRecording) -> Void
    private var active: WatchVoiceRecording?
    private var seconds = 0.0
    var isRecording = false
    var stats: (seconds: Double, level: Double, lastInput: Date) {
        let gain = Double(Fixture.db)
        return (seconds, gain.isFinite ? (gain + 52) / 42 : gain, Date())
    }
    init(spool: WatchVoiceSpool, ready: @escaping @Sendable (WatchVoiceRecording) -> Void,
         failed: @escaping @Sendable () -> Void) {
        self.spool = spool
        self.ready = ready
        Fixture.lastAudio = self
    }
    func start() throws {
        try resume()
        Self.starts += 1
    }
    func pause() { isRecording = false }
    func resume() throws {
        guard Fixture.mayRecord else { throw CocoaError(.fileWriteUnknown) }
        isRecording = true
        if let active { try append(active) }
    }
    private func append(_ entry: WatchVoiceRecording) throws {
        let url = try spool.makeRecording(entry)
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(Data(repeating: 0xab, count: 128))
        try data.write(to: url)
        seconds += 1
    }
    func stop(discarding: Bool = false) {
        isRecording = false
        Self.stops += 1
    }
    func promoteToDay(_ single: WatchVoiceRecording) throws {
        precondition(active?.id == single.id)
        let ambient = WatchVoiceRecording(id: single.id, startedAt: single.startedAt, isAmbient: true)
        _ = try spool.makeRecording(ambient)
        active = nil
    }
    func mark(_ entry: WatchVoiceRecording?) {
        if !isRecording { active = entry }
        Self.marks.append(entry?.id)
    }
}

enum DaySegmentWriter {
    typealias Preview = @Sendable (WatchVoiceRecording, Int, Data) -> Void
    static func recover(in spool: WatchVoiceSpool) {}
}
