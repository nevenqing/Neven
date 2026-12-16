import AVFoundation
import Darwin
import Foundation
import SwiftUI
import WatchConnectivity
import WatchKit

enum WatchVoiceStatus: Equatable {
    case ready, waiting, transcribing, needsAttention, saved, discarded
    case microphoneDenied, failedToStart, failedToSave, cleanupPending
}

@MainActor
final class WatchVoiceRecorder: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchVoiceRecorder()

    @Published private(set) var startedAt: Date?
    @Published private(set) var isStarting = false
    @Published private(set) var isPaused = false
    @Published private(set) var status: WatchVoiceStatus = .ready

    private let spool = WatchVoiceSpool.local
    private let connection = WCSession.default
    private var recording: WatchVoiceRecording?
    private var recorder: AVAudioRecorder?
    private var pausedDuration: TimeInterval = 0
    private var latestStoppedID: UUID?
    private var recentTransfers: [UUID: Date] = [:]
    private var lastWake: [UUID: Date] = [:]
    private var lastFeedback: WatchVoiceFeedback?
    private var reconciledIDs = Set<UUID>()
    private var cleanupIDs = Set<UUID>()
    private var progressTimeout: Task<Void, Never>?

    override init() {
        super.init()
        connection.delegate = self
        connection.activate()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
    }

    func begin() {
        guard recorder == nil, !isStarting else { return }
        isStarting = true
        latestStoppedID = nil
        progressTimeout?.cancel()
        status = .ready
        Task {
            defer { isStarting = false }
            guard await AVAudioApplication.requestRecordPermission() else {
                status = .microphoneDenied
                return
            }
            guard WKApplication.shared().applicationState != .background else { return }
            let session = AVAudioSession.sharedInstance()
            let entry = WatchVoiceRecording()
            do {
                try session.setCategory(.record, mode: .default)
                try session.setActive(true)
                let url = try spool.makeRecording(entry)
                let audio = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000
                ])
                audio.isMeteringEnabled = true
                guard audio.record() else { throw CocoaError(.fileWriteUnknown) }
                recorder = audio
                recording = entry
                startedAt = entry.startedAt
                WKInterfaceDevice.current().play(.start)
            } catch {
                try? session.setActive(false)
                try? spool.remove(entry.id)
                status = .failedToStart
            }
        }
    }

    // currentTime is the audio timeline. Wall time includes pauses and time
    // spent requesting permission. Read it before pausing the recorder.
    var elapsed: TimeInterval {
        isPaused ? pausedDuration : (recorder?.currentTime ?? 0)
    }

    func level() -> Double {
        guard let recorder, !isPaused, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let power = Double(recorder.averagePower(forChannel: 0))
        guard power.isFinite else { return 0 }
        let normalized = min(1, max(0, (power + 52) / 42))
        return normalized * normalized
    }

    func pause() {
        guard let recorder, !isPaused else { return }
        pausedDuration = recorder.currentTime
        recorder.pause()
        isPaused = true
    }

    @discardableResult
    func resume() -> Bool {
        guard let recorder, isPaused else { return false }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            guard recorder.record() else { return false }
            isPaused = false
            return true
        } catch {
            return false
        }
    }

    private func finishSession() {
        recorder?.stop()
        recorder = nil
        recording = nil
        startedAt = nil
        isPaused = false
        pausedDuration = 0
        try? AVAudioSession.sharedInstance().setActive(false)
        WKInterfaceDevice.current().play(.stop)
    }

    // Only the explicitly confirmed take is discarded. Keep its ID excluded
    // from delivery until removal succeeds, including while showing the dialog.
    @discardableResult
    func discard() -> Bool {
        guard let entry = recording else { return false }
        pause()
        do {
            try spool.remove(entry.id)
        } catch {
            return false
        }
        finishSession()
        latestStoppedID = nil
        status = .discarded
        return true
    }

    func stop() {
        guard let entry = recording else { return }
        finishSession()
        if isPlayable(entry.id) {
            latestStoppedID = entry.id
            status = .waiting
            deliverPending(justValidated: entry.id)
        } else {
            try? spool.remove(entry.id)
            status = .failedToSave
        }
    }

    private var lastReport: String?
    private func report(_ event: String) {
        let state = "active=\(connection.activationState.rawValue) reachable=\(connection.isReachable) installed=\(connection.isCompanionAppInstalled) files=\(connection.outstandingFileTransfers.count) info=\(connection.outstandingUserInfoTransfers.count)"
        let report = event + " " + state
        guard report != lastReport else { return }
        do {
            try report.write(to: URL.cachesDirectory.appendingPathComponent("voice-state.txt"), atomically: true, encoding: .utf8)
            lastReport = report
        } catch { lastReport = nil }
    }

    private var scheduledRetry = false
    private var hasPendingTransfers = false
    private var preferredWakeID: UUID?
    private var lastInteractiveWake = Date.distantPast

    private func nextWake(in pending: [WatchVoiceRecording], now: Date) -> WatchVoiceRecording? {
        // A stop may precede activation or reachability. Preserve that priority
        // until the next interactive send, even if an older item just woke iPhone.
        if let preferredWakeID,
           let fresh = pending.first(where: { $0.id == preferredWakeID }),
           lastWake[fresh.id] == nil { return fresh }
        guard now.timeIntervalSince(lastInteractiveWake) > 5 else { return nil }
        // Try unsent recordings newest-first, then rotate least recently tried
        // IDs. A missing receipt must not monopolize future reachability wakes.
        return pending.reversed().min {
            (lastWake[$0.id] ?? .distantPast) < (lastWake[$1.id] ?? .distantPast)
        }
    }

    func retryAfterReconnect() async {
        scheduledRetry = false
        deliverPending()
        // Every stop and saved receipt refreshes the queue on this actor. Only
        // poll reachability here, without reopening every manifest twice a second.
        for _ in 0..<8 {
            if !hasPendingTransfers { break }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            if connection.isReachable { deliverPending(); break }
        }
    }

    func deliverPending() {
        deliverPending(justValidated: nil)
    }

    private func deliverPending(justValidated: UUID?) {
        defer { report("queue") }
        if let justValidated { preferredWakeID = justValidated }
        for id in Array(cleanupIDs) { receiveSaved(id) }
        // A stored receipt can outlive either process. Reconcile before sending
        // bytes, without allowing a previous take to change the visible result.
        if connection.activationState == .activated,
           let feedback = WatchVoiceFeedback(metadata: connection.receivedApplicationContext) {
            receive(feedback)
        }
        let all = spool.pending().filter { $0.id != recording?.id }
        // A local recording discovered again must be eligible for a fresh receipt.
        reconciledIDs.subtract(all.lazy.map(\.id))
        if connection.activationState == .activated {
            let query = WatchVoiceQuery(ids: all.reversed().map(\.id))
            let previous = WatchVoiceQuery(metadata: connection.applicationContext)?.ids ?? []
            if previous != query.ids { try? connection.updateApplicationContext(query.metadata) }
        }
        // Keep the watch copy until the text is confirmed. If iPhone already
        // holds the audio, avoid waking it and resending the same failed clips.
        let received = Set(lastFeedback?.pending ?? [])
        let pending = all.filter { !received.contains($0.id) && !cleanupIDs.contains($0.id) }
        hasPendingTransfers = !pending.isEmpty
        guard !all.isEmpty else { return }
        if !scheduledRetry && (!pending.isEmpty || !cleanupIDs.isEmpty) {
            scheduledRetry = true
            WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: Date().addingTimeInterval(90), userInfo: nil) { [weak self] error in
                if error != nil { Task { @MainActor in self?.scheduledRetry = false } }
            }
        }
        guard connection.activationState == .activated, !pending.isEmpty else { return }
        // Keep the durable file queue even if the interactive wake fails.
        var wakePacket: (id: UUID, payload: [String: Any])?
        let now = Date()
        if connection.isReachable, let entry = nextWake(in: pending, now: now) {
            preferredWakeID = nil
            lastInteractiveWake = now
            lastWake[entry.id] = now
            let payload = packet(entry)
            if payload["audio"] != nil { wakePacket = (entry.id, payload) }
            connection.sendMessage(payload, replyHandler: nil) { [weak self] error in
                let code = (error as NSError).code
                Task { @MainActor in self?.report("send error \(code)") }
            }
        }
        let queued = Set(connection.outstandingFileTransfers.compactMap {
            WatchVoiceRecording(metadata: $0.file.metadata)?.id
        })
        lazy var queuedInfo = Set(connection.outstandingUserInfoTransfers.compactMap {
            WatchVoiceRecording(metadata: $0.userInfo)?.id
        })
        for entry in pending where !queued.contains(entry.id) {
            guard recentTransfers[entry.id].map({ Date().timeIntervalSince($0) < 120 }) != true,
                  entry.id == justValidated || isPlayable(entry.id) else { continue }
            recentTransfers[entry.id] = Date()
            connection.transferFile(spool.audio(for: entry.id), metadata: entry.metadata)
            if !queuedInfo.contains(entry.id) {
                if let wakePacket, wakePacket.id == entry.id {
                    connection.transferUserInfo(wakePacket.payload)
                } else {
                    connection.transferUserInfo(packet(entry))
                }
            }
        }
    }

    private func packet(_ entry: WatchVoiceRecording) -> [String: Any] {
        var message = entry.metadata
        let url = spool.audio(for: entry.id)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 0, size <= 60 * 1024, let data = try? Data(contentsOf: url) {
            message["audio"] = data
        }
        return message
    }

    private func isPlayable(_ id: UUID) -> Bool {
        guard let file = try? AVAudioFile(forReading: spool.audio(for: id)) else { return false }
        return file.length > 0
    }

    func handleConnectivityWake() async {
        if connection.activationState != .activated { connection.activate() }
        // SwiftUI must keep the wake alive while WatchConnectivity delivers its callbacks.
        for _ in 0..<60 {
            if connection.activationState == .activated, !connection.hasContentPending { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        deliverPending()
    }

    @objc nonisolated private func interrupted(_ notification: Notification) {
        guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor [weak self] in
            // A paused take may be awaiting a discard decision. Do not send it.
            guard let self, !isPaused else { return }
            stop()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in self?.deliverPending() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.deliverPending() }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard error != nil, let entry = WatchVoiceRecording(metadata: fileTransfer.file.metadata) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            recentTransfers.removeValue(forKey: entry.id)
            try? await Task.sleep(for: .seconds(10))
            deliverPending()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        self.session(session, didReceiveUserInfo: message)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        self.session(session, didReceiveUserInfo: applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let id = WatchVoiceRecording.savedID(userInfo) {
            Task { @MainActor [weak self] in self?.receiveSaved(id) }
        } else if let feedback = WatchVoiceFeedback(metadata: userInfo) {
            Task { @MainActor [weak self] in self?.receive(feedback) }
        }
    }

    private func receive(_ feedback: WatchVoiceFeedback) {
        if let lastFeedback, feedback.updatedAt <= lastFeedback.updatedAt { return }
        lastFeedback = feedback
        // Progress updates repeat up to 256 historical receipts. Remember only
        // confirmed absences in this snapshot. Active takes and errors retry.
        reconciledIDs.formIntersection(feedback.saved)
        for id in feedback.saved where !reconciledIDs.contains(id) {
            if receiveSaved(id) { reconciledIDs.insert(id) }
        }
        guard let id = latestStoppedID, recording == nil, !isStarting,
              status != .saved, status != .cleanupPending else { return }
        if feedback.transcribing == id {
            status = .transcribing
            progressTimeout?.cancel()
            progressTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                guard let self, latestStoppedID == id, status == .transcribing else { return }
                status = .waiting
            }
        } else if feedback.needsAttention.contains(id) {
            progressTimeout?.cancel()
            status = .needsAttention
        }
    }

    @discardableResult
    private func receiveSaved(_ id: UUID) -> Bool {
        guard recording?.id != id else { return false }
        // fileExists also reports false while protected files are inaccessible.
        guard access(spool.audio(for: id).path, F_OK) == 0 else {
            return errno == ENOENT && !cleanupIDs.contains(id)
        }
        for transfer in connection.outstandingUserInfoTransfers
        where WatchVoiceRecording(metadata: transfer.userInfo)?.id == id { transfer.cancel() }
        for transfer in connection.outstandingFileTransfers
        where WatchVoiceRecording(metadata: transfer.file.metadata)?.id == id { transfer.cancel() }
        let current = latestStoppedID == id && recording == nil && !isStarting
        if current { progressTimeout?.cancel() }
        do {
            try spool.remove(id)
            cleanupIDs.remove(id)
            recentTransfers.removeValue(forKey: id)
            lastWake.removeValue(forKey: id)
            if preferredWakeID == id { preferredWakeID = nil }
            if current { status = .saved }
            return true
        } catch {
            cleanupIDs.insert(id)
            if current { status = .cleanupPending }
            return false
        }
    }
}
