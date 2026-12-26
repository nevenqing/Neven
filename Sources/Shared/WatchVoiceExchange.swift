import Foundation

struct WatchVoiceRecording: Codable, Identifiable, Sendable {
    let id: UUID
    let startedAt: Date

    // A distinct wire type prevents old phones from importing background speech as notes.
    private let ambient: Bool?
    var isAmbient: Bool { ambient == true }
    var metadata: [String: Any] {
        ["kind": isAmbient ? "dot.ambient.v1" : "suishou.voice.v1", "id": id.uuidString, "startedAt": startedAt.timeIntervalSince1970]
    }

    init(id: UUID = UUID(), startedAt: Date = Date(), isAmbient: Bool = false) {
        self.ambient = isAmbient ? true : nil
        self.id = id
        self.startedAt = startedAt
    }

    init?(metadata: [String: Any]?) {
        guard let kind = metadata?["kind"] as? String, kind == "suishou.voice.v1" || kind == "dot.ambient.v1",
              let rawID = metadata?["id"] as? String, let id = UUID(uuidString: rawID),
              let timestamp = metadata?["startedAt"] as? Double, timestamp.isFinite else { return nil }
        self.init(id: id, startedAt: Date(timeIntervalSince1970: timestamp), isAmbient: kind == "dot.ambient.v1")
    }

    func receipt(isTask: Bool) -> [String: Any] {
        ["kind": "suishou.voice.saved.v1", "id": id.uuidString, "isTask": isTask]
    }

    static func savedID(_ info: [String: Any]) -> UUID? {
        guard info["kind"] as? String == "suishou.voice.saved.v1",
              let rawID = info["id"] as? String else { return nil }
        return UUID(uuidString: rawID)
    }

    // A confirmed empty take or an explicit deletion is terminal, but it
    // must never be interpreted as a newly saved note by an older watch.
    var discardReceipt: [String: Any] {
        ["kind": "suishou.voice.discarded.v1", "id": id.uuidString]
    }

    var emptyReceipt: [String: Any] {
        var info = discardReceipt
        info["noSpeech"] = true
        return info
    }

    static func discardedID(_ info: [String: Any]) -> UUID? {
        guard info["kind"] as? String == "suishou.voice.discarded.v1",
              let rawID = info["id"] as? String else { return nil }
        return UUID(uuidString: rawID)
    }
}

/// Each recording stays in its own directory until saved or explicitly discarded.
struct WatchVoiceSpool: Sendable {
    let root: URL

    static let local = WatchVoiceSpool(root: URL.applicationSupportDirectory
        .appendingPathComponent("SuishouWatchVoice", isDirectory: true))

    private var files: FileManager { .default }

    func makeRecording(_ recording: WatchVoiceRecording) throws -> URL {
        let directory = directory(for: recording.id)
        try createDirectory(directory)
        try JSONEncoder().encode(recording).write(to: manifest(in: directory), options: .atomic)
        return audio(in: directory)
    }

    func receive(_ recording: WatchVoiceRecording, from source: URL) throws {
        let destination = directory(for: recording.id)
        if files.fileExists(atPath: audio(in: destination).path) { return }
        let staging = root.appendingPathComponent(".\(UUID())", isDirectory: true)
        try createDirectory(staging)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source, to: audio(in: staging))
        try JSONEncoder().encode(recording).write(to: manifest(in: staging), options: .atomic)
        try files.moveItem(at: staging, to: destination)
    }

    func pending() -> [WatchVoiceRecording] {
        let directories = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                           options: .skipsHiddenFiles)) ?? []
        return directories.compactMap { directory -> WatchVoiceRecording? in
            guard let data = try? Data(contentsOf: manifest(in: directory)),
                  let recording = try? JSONDecoder().decode(WatchVoiceRecording.self, from: data),
                  directory.lastPathComponent == recording.id.uuidString,
                  (try? audio(in: directory).resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ $0 > 0 }) == true
            else { return nil }
            return recording
        }
        .sorted { $0.startedAt < $1.startedAt }
    }

    func audio(for id: UUID) -> URL { audio(in: directory(for: id)) }

    func remove(_ id: UUID) throws {
        do { try files.removeItem(at: directory(for: id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }

    private func createDirectory(_ url: URL) throws {
        try files.createDirectory(at: url, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        // The parent is kept out of device backups because it contains only transient audio.
        var directory = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    private func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func manifest(in directory: URL) -> URL { directory.appendingPathComponent("recording.json") }
    private func audio(in directory: URL) -> URL { directory.appendingPathComponent("recording.m4a") }
}

/// Each direction publishes a bounded, replaceable snapshot. No audio or text
/// travels in application context. The v1 per-recording receipt still works.
struct WatchVoiceQuery: Codable, Sendable {
    private static let key = "suishou.voice.query.v1"
    let ids: [UUID]

    init(ids: [UUID]) { self.ids = Array(ids.prefix(128)) }

    var metadata: [String: Any] { [Self.key: ids.map(\.uuidString)] }

    init?(metadata: [String: Any]) {
        guard let strings = metadata[Self.key] as? [String], strings.count <= 128 else { return nil }
        ids = strings.compactMap(UUID.init(uuidString:))
    }
}

struct WatchVoiceFeedback: Codable, Sendable {
    private static let key = "suishou.voice.feedback.v1"
    let saved: [UUID]
    // Older phones only created notes. Never treat this optional hint as a receipt.
    let savedTasks: Set<UUID>?
    let discarded: [UUID]?
    // This optional hint only describes a discarded take. It never authorizes removal.
    let noSpeech: Set<UUID>?
    let pending: [UUID]
    let needsAttention: [UUID]
    let transcribing: UUID?
    let updatedAt: Date
    let testUntil: Date?
    var todayCount: Int? = nil

    init(saved: [UUID], savedTasks: Set<UUID> = [], pending: [UUID], needsAttention: [UUID],
         transcribing: UUID?, updatedAt: Date = Date(), discarded: [UUID] = [], noSpeech: Set<UUID> = [],
         testUntil: Date? = nil) {
        self.saved = Array(saved.prefix(256))
        self.savedTasks = savedTasks.isEmpty ? nil : savedTasks.intersection(self.saved)
        self.discarded = discarded.isEmpty ? nil : Array(discarded.prefix(256))
        self.noSpeech = noSpeech.isEmpty ? nil : noSpeech.intersection(self.discarded ?? [])
        self.pending = Array(pending.prefix(128))
        self.needsAttention = Array(needsAttention.prefix(128))
        self.transcribing = transcribing
        self.updatedAt = updatedAt
        self.testUntil = testUntil
    }

    var metadata: [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.key: data]
    }

    init?(metadata: [String: Any]) {
        guard let data = metadata[Self.key] as? Data,
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = decoded
    }
}

// Best-effort progress for a short, explicitly started setup test. Never
// submit a second copy of audio or change the normal delivery protocol.
struct WatchVoiceSignal: Codable, Sendable {
    enum Phase: String, Codable, Sendable { case began, ended, cancelled, denied, failed, empty }
    let recording: WatchVoiceRecording
    let phase: Phase
    var metadata: [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return ["suishou.voice.signal.v1": data]
    }
    static func decode(_ metadata: [String: Any]) -> Self? {
        guard let data = metadata["suishou.voice.signal.v1"] as? Data, data.count < 1024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

// The replaceable day state travels beside (never instead of) receipt queries.
// Commands are session-scoped and expire. Only a preview subscription can be
// delivered by background context, never a delayed pause, resume or stop.
struct WatchDayState: Codable, Equatable, Sendable {
    enum Phase: String, Codable { case recording, marked, paused, ended }
    let session: UUID
    let start: Date
    let elapsed: TimeInterval
    let phase: Phase
    let limited: Bool
    var updated = Date()
    var previewUnavailable: Bool? = nil
    var markID: UUID? = nil
    // A pause/resume or mark/save cycle invalidates controls for the old phase.
    var phaseID: UUID? = nil

    var active: Bool { phase != .ended }
    func duration(at now: Date) -> TimeInterval {
        elapsed + ((phase == .recording || phase == .marked) ? max(0, now.timeIntervalSince(updated)) : 0)
    }
    var metadata: [String: Any] { ["dot.day.state": (try? JSONEncoder().encode(self)) ?? Data()] }
    static func decode(_ payload: [String: Any]) -> Self? {
        guard let data = payload["dot.day.state"] as? Data, data.count < 1024,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.elapsed >= 0, value.start <= value.updated,
              value.updated.timeIntervalSinceNow < 30 else { return nil }
        return value
    }
}

// A replaceable context may invite a callback, but never carries an action.
// The phone must still be waiting when the watch actually calls back.
struct WatchDayInvitation: Codable, Equatable, Sendable {
    let session: UUID
    let id: UUID
    let sent: Date
    var expires: Date { sent.addingTimeInterval(6) }
    var metadata: [String: Any] { ["dot.day.invite": (try? JSONEncoder().encode(self)) ?? Data()] }

    static func decode(_ payload: [String: Any], now: Date = .now) -> Self? {
        guard let data = payload["dot.day.invite"] as? Data, data.count < 512,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.sent.timeIntervalSince(now) < 5, value.expires > now else { return nil }
        return value
    }
}

struct WatchDayRequest: Codable, Sendable {
    enum Action: String, Codable {
        case listen, leave, pause, resume, stop, status, beginMark, saveMark
        var subscription: Bool { self == .listen || self == .leave }
    }
    let session: UUID
    let action: Action
    var sent = Date()
    var previewID: UUID? = nil
    var markID: UUID? = nil
    var phaseID: UUID? = nil
    var commandID: UUID? = nil
    var invitation: WatchDayInvitation? {
        guard let commandID, !action.subscription, action != .status else { return nil }
        return .init(session: session, id: commandID, sent: sent)
    }
    var expires: Date { sent.addingTimeInterval(action.subscription ? 18 : 6) }
    var metadata: [String: Any] { ["dot.day.request": (try? JSONEncoder().encode(self)) ?? Data()] }
    static func decode(_ payload: [String: Any]) -> Self? {
        guard let data = payload["dot.day.request"] as? Data, data.count < 1024,
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return value
    }
    func accepts(_ state: WatchDayState, after latest: Date, now: Date) -> Bool {
        guard state.active, state.session == session, sent > latest,
              phaseID == nil || phaseID == state.phaseID,
              sent.timeIntervalSince(now) < 5, expires > now else { return false }
        switch action {
        case .pause, .beginMark: return state.phase == .recording
        case .saveMark: return state.phase == .marked && markID != nil && markID == state.markID
        case .resume: return state.phase == .paused
        case .stop: return state.phase != .marked
        default: return true
        }
    }
}

// Best-effort side channel. Never a WatchVoiceRecording, a queue item or a
// receipt. A final file replaces the preview by original clip ID.
struct WatchDayPacket: Sendable {
    let session: UUID
    let clip: UUID
    let start: Date
    let offset: Int
    let bytes: Data
    var previewID: UUID? = nil
    var metadata: [String: Any] {
        var payload: [String: Any] = ["dot.day.ima4": bytes, "session": session.uuidString, "clip": clip.uuidString,
         "start": start.timeIntervalSince1970, "offset": offset]
        payload["previewID"] = previewID?.uuidString
        return payload
    }
    static func decode(_ payload: [String: Any]) -> Self? {
        guard let data = payload["dot.day.ima4"] as? Data, !data.isEmpty, data.count <= 34 * 768,
              data.count.isMultiple(of: 34),
              let session = (payload["session"] as? String).flatMap(UUID.init(uuidString:)),
              let clip = (payload["clip"] as? String).flatMap(UUID.init(uuidString:)),
              let start = payload["start"] as? Double, start.isFinite,
              let offset = payload["offset"] as? Int, offset >= 0 else { return nil }
        return Self(session: session, clip: clip, start: Date(timeIntervalSince1970: start), offset: offset, bytes: data,
                    previewID: (payload["previewID"] as? String).flatMap(UUID.init(uuidString:)))
    }
}

// Only a count travels with the background receipts. Visible text is fetched by the
// foreground watch on demand, without retaining a transcription in the complication.
struct WatchReviewRequest: Codable, Sendable {
    var id: UUID? = nil
    var offset: Int = 0
    private static let key = "bracket.review.request.v1"
    var metadata: [String: Any] { [Self.key: (try? JSONEncoder().encode(self)) ?? Data()] }
    static func decode(_ payload: [String: Any]) -> Self? {
        guard let data = payload[key] as? Data, data.count < 512,
              let result = try? JSONDecoder().decode(Self.self, from: data), result.offset >= 0 else { return nil }
        return result
    }
}

struct WatchReviewPage: Codable, Sendable {
    struct Row: Codable, Sendable, Identifiable {
        let id: UUID
        let date: Date
        let task: Bool
        let text: String
    }
    let date: Date
    let count: Int
    var rows: [Row] = []
    var next: Int? = nil
    private static let key = "bracket.review.page.v1"
    var metadata: [String: Any] {
        guard let data = try? JSONEncoder().encode(self), data.count < 50000 else { return [:] }
        return [Self.key: data]
    }
    static func decode(_ payload: [String: Any]) -> Self? {
        guard let data = payload[key] as? Data, data.count < 50000,
              let page = try? JSONDecoder().decode(Self.self, from: data),
              Calendar.current.isDateInToday(page.date), page.rows.count <= 12, page.count >= page.rows.count,
              page.rows.allSatisfy({ Calendar.current.isDateInToday($0.date) }) else { return nil }
        return page
    }
}

/// One local counter per day. Progress is based on captured audio, excluding pauses;
/// session checkpoints make the same heartbeat or stop safe to process twice.
struct WatchDayCounter: Codable {
    var at: Date = .distantPast
    var seconds: TimeInterval = 0
    var session: UUID?
    var elapsed: TimeInterval = 0

    mutating func update(_ id: UUID, elapsed total: TimeInterval, at date: Date) {
        let calendar = Calendar.current
        if !calendar.isDate(at, inSameDayAs: date) { seconds = 0 }
        let delta = max(0, total - (session == id ? elapsed : 0))
        seconds += min(delta, date.timeIntervalSince(calendar.startOfDay(for: date)))
        elapsed = total
        session = id
        at = date
    }
}
