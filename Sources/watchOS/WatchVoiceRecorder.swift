import AVFoundation
import Darwin
import Foundation
import SwiftUI
import WatchConnectivity
import WatchKit

enum WatchVoiceStatus: Equatable {
    case ready, waiting, received, transcribing, awaitingResult, needsAttention, saved, savedTask, discarded
    case awaitingRead
    case microphoneDenied, failedToStart, noSpeech, cleanupPending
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
    // Keep the terminal result with any failed deletion. Retrying that
    // deletion must not turn a discarded take into a successful note.
    private var cleanup: [UUID: WatchVoiceStatus] = [:]
    private var progressTimeout: Task<Void, Never>?

    override init() {
        super.init()
        DaySegmentWriter.recover(in: spool)
        connection.delegate = self
        connection.activate()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
    }

    private var reportedStart: UUID?

    private func signal(_ phase: WatchVoiceSignal.Phase, _ entry: WatchVoiceRecording) {
        guard connection.activationState == .activated, connection.isReachable else { return }
        let cached = WatchVoiceFeedback(metadata: connection.receivedApplicationContext)
        let feedback = (cached?.updatedAt ?? .distantPast) > (lastFeedback?.updatedAt ?? .distantPast) ? cached : lastFeedback
        guard let until = feedback?.testUntil, until > Date() else { return }
        if phase == .began {
            guard reportedStart != entry.id else { return }
            reportedStart = entry.id
        }
        connection.sendMessage(WatchVoiceSignal(recording: entry, phase: phase).metadata,
                               replyHandler: nil, errorHandler: { _ in })
    }

    @Published private(set) var dayStartedAt: Date?
    @Published private(set) var markedClip: WatchVoiceRecording?
    @Published private(set) var dayPaused = false
    @Published private(set) var dayMessage: String?
    private var stream: WatchDayStream?
    private var monitor: Task<Void, Never>?
    private var resumedAt = Date()
    private var daySessionID: UUID?
    var dayElapsed: TimeInterval { stream?.stats.seconds ?? 0 }

    // Called only by the confirmation button. Foreground changes, Siri and
    // the complication must never opt a user into ambient recording.
    func beginDay() {
        guard stream == nil, recorder == nil, recording == nil, !isStarting else { return }
        isStarting = true
        dayMessage = nil
        Task { [self] in
            defer { isStarting = false }
            guard await AVAudioApplication.requestRecordPermission() else {
                status = .microphoneDenied
                return
            }
            guard WKApplication.shared().applicationState == .active else { return }
            let session = AVAudioSession.sharedInstance()
            let token = UUID()
            let audio = WatchDayStream(spool: spool) { [weak self] clip in
                Task { @MainActor in self?.completedSegment(clip) }
            } failed: { [weak self] in
                Task { @MainActor in
                    guard self?.daySessionID == token else { return }
                    self?.endDay("写入失败，请检查空间")
                }
            }
            do {
                try session.setCategory(.record, mode: .default)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try session.setActive(true)
                try audio.start()
            } catch {
                try? session.setActive(false)
                status = .failedToStart
                dayMessage = "全天记录未启动，请重试"
                return
            }
            WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
            daySessionID = token
            stream = audio
            resumedAt = Date()
            dayStartedAt = resumedAt
            dayPaused = false
            latestStoppedID = nil
            status = .ready
            WKInterfaceDevice.current().play(.start)
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard let self, daySessionID == token, let stream else { return }
                    if !dayPaused, Date().timeIntervalSince(max(resumedAt, stream.stats.lastInput)) > 12 {
                        endDay("麦克风中断，请重新开启")
                        return
                    }
                    let battery = WKInterfaceDevice.current().batteryLevel
                    if battery >= 0, battery <= 0.15, dayMessage == nil {
                        dayMessage = "电量较低，留意续航"
                        WKInterfaceDevice.current().play(.notification)
                    }
                    if let bytes = try? spool.root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                       bytes < 24 * 1024 * 1024 {
                        endDay("空间不足，全天记录已结束")
                        return
                    }
                }
            }
        }
    }

    func toggleMark() {
        guard let stream else { return }
        if let clip = markedClip {
            latestStoppedID = clip.id
            preferredWakeID = clip.id
            status = .awaitingRead
            markedClip = nil
            stream.mark(nil)
            signal(.ended, clip)
            WKInterfaceDevice.current().play(.stop)
        } else if !dayPaused {
            let clip = WatchVoiceRecording()
            progressTimeout?.cancel()
            latestStoppedID = nil
            status = .ready
            stream.mark(clip)
            markedClip = clip
            signal(.began, clip)
            WKInterfaceDevice.current().play(.start)
        }
    }

    private func completedSegment(_ clip: WatchVoiceRecording) {
        if !clip.isAmbient, !FileManager.default.fileExists(atPath: spool.audio(for: clip.id).path) {
            if latestStoppedID == clip.id { status = .noSpeech }
            signal(.empty, clip)
            return
        }
        deliverPending()
    }

    func toggleDayPause() {
        guard let stream, markedClip == nil else { return }
        if dayPaused {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try stream.resume()
                resumedAt = Date()
                dayPaused = false
            } catch { endDay("无法恢复，请重新开启") }
        } else {
            stream.pause()
            dayPaused = true
        }
    }

    func endDay(_ message: String = "全天记录已结束") {
        guard let stream else { return }
        if markedClip != nil { toggleMark() }
        monitor?.cancel()
        daySessionID = nil
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = false
        stream.stop()
        self.stream = nil
        dayStartedAt = nil
        dayPaused = false
        dayMessage = message
        try? AVAudioSession.sharedInstance().setActive(false)
        WKInterfaceDevice.current().play(.stop)
        deliverPending()
    }

    // Finish immediately, even in the background. A foreground request can
    // suspend, so only start if the same mode is still idle on return.
    func quickCaptureGesture(activate: () async throws -> Void) async rethrows {
        guard !isStarting, !dayPaused else { return }
        if markedClip != nil { toggleMark(); return }
        if startedAt != nil { stop(); return }
        let day = dayStartedAt
        try await activate()
        guard day == dayStartedAt, markedClip == nil, startedAt == nil else { return }
        if day != nil { toggleMark() } else { begin() }
    }

    func begin() {
        guard stream == nil, recorder == nil, !isStarting else { return }
        isStarting = true
        dayMessage = nil
        latestStoppedID = nil
        progressTimeout?.cancel()
        status = .ready
        Task {
            defer { isStarting = false }
            guard await AVAudioApplication.requestRecordPermission() else {
                signal(.denied, WatchVoiceRecording())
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
                signal(.began, entry)
            } catch {
                try? session.setActive(false)
                try? spool.remove(entry.id)
                signal(.failed, entry)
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
        if let stream { return dayPaused ? 0 : stream.stats.level }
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
        signal(.cancelled, entry)
        status = .discarded
        return true
    }

    func stop() {
        guard let entry = recording else { return }
        finishSession()
        // The file may still be finalizing or temporarily protected. A failed
        // read does not prove the recording is empty.
        if (try? spool.audio(for: entry.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 {
            try? spool.remove(entry.id)
            signal(.empty, entry)
            status = .noSpeech
            return
        }
        signal(.ended, entry)
        latestStoppedID = entry.id
        preferredWakeID = entry.id
        status = .awaitingRead
        deliverPending()
        guard status == .awaitingRead else { return }
        // Give the codec one short retry and one background opportunity. A
        // damaged file alone must not create a recurring wake-up loop.
        scheduleRetry()
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, latestStoppedID == entry.id, status == .awaitingRead else { return }
            deliverPending()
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
        // Every stop and terminal receipt refreshes the queue on this actor. Only
        // poll reachability here, without reopening every manifest twice a second.
        for _ in 0..<8 {
            if !hasPendingTransfers { break }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            if connection.isReachable { deliverPending(); break }
        }
    }

    private func scheduleRetry() {
        guard !scheduledRetry else { return }
        scheduledRetry = true
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: Date().addingTimeInterval(90), userInfo: nil) { [weak self] error in
            if error != nil { Task { @MainActor in self?.scheduledRetry = false } }
        }
    }

    func deliverPending() {
        defer { report("queue") }
        for (id, result) in cleanup { receiveReceipt(id, result: result) }
        // A stored receipt can outlive either process. Reconcile before sending
        // bytes, without allowing a previous take to change the visible result.
        if connection.activationState == .activated,
           let feedback = WatchVoiceFeedback(metadata: connection.receivedApplicationContext) {
            receive(feedback)
        }
        // On a cold launch the microphone can be ready before WCSession.
        if let recording, reportedStart != recording.id { signal(.began, recording) }
        let all = spool.pending().filter { $0.id != recording?.id }
            .sorted { $0.isAmbient && !$1.isAmbient }
        // A local recording discovered again must be eligible for a fresh receipt.
        reconciledIDs.subtract(all.lazy.map(\.id))
        if connection.activationState == .activated {
            let query = WatchVoiceQuery(ids: all.reversed().map(\.id))
            let previous = WatchVoiceQuery(metadata: connection.applicationContext)?.ids ?? []
            if previous != query.ids { try? connection.updateApplicationContext(query.metadata) }
        }
        guard !all.isEmpty else { hasPendingTransfers = false; return }
        // Keep the watch copy until a terminal receipt. If iPhone already
        // holds the audio, avoid waking it and resending the same failed clips.
        var received = Set(lastFeedback?.pending ?? [])
        if let feedback = lastFeedback {
            received.formUnion(feedback.needsAttention)
            if let id = feedback.transcribing { received.insert(id) }
        }
        // Do not decode the whole offline backlog again on every reachability
        // change. Recheck a queued file only if we actually send its bytes.
        let now = Date()
        var queued = Set(connection.outstandingFileTransfers.compactMap {
            WatchVoiceRecording(metadata: $0.file.metadata)?.id
        })
        for (id, sent) in recentTransfers where now.timeIntervalSince(sent) < 120 {
            queued.insert(id)
        }
        let pending = all.filter {
            !received.contains($0.id) && cleanup[$0.id] == nil && (queued.contains($0.id) || isPlayable($0.id))
        }
        if status == .awaitingRead, let id = latestStoppedID, pending.contains(where: { $0.id == id }) {
            status = .waiting
        }
        hasPendingTransfers = !pending.isEmpty
        if !pending.isEmpty { scheduleRetry() }
        guard connection.activationState == .activated, !pending.isEmpty else { return }
        // Keep the durable file queue even if the interactive wake fails.
        var wakePacket: (id: UUID, payload: [String: Any])?
        if connection.isReachable, let entry = nextWake(in: pending.filter({ !$0.isAmbient }), now: now),
           !queued.contains(entry.id) || isPlayable(entry.id) {
            if preferredWakeID == entry.id { preferredWakeID = nil }
            lastInteractiveWake = now
            lastWake[entry.id] = now
            let payload = packet(entry)
            if payload["audio"] != nil { wakePacket = (entry.id, payload) }
            connection.sendMessage(payload, replyHandler: nil) { [weak self] error in
                let code = (error as NSError).code
                Task { @MainActor in self?.report("send error \(code)") }
            }
        }
        lazy var queuedInfo = Set(connection.outstandingUserInfoTransfers.compactMap {
            WatchVoiceRecording(metadata: $0.userInfo)?.id
        })
        for entry in pending.reversed() where !queued.contains(entry.id) {
            recentTransfers[entry.id] = now
            connection.transferFile(spool.audio(for: entry.id), metadata: entry.metadata)
            if !entry.isAmbient, !queuedInfo.contains(entry.id) {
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
        guard let file = try? AVAudioFile(forReading: spool.audio(for: id)), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { return false }
        do {
            try file.read(into: buffer)
            return buffer.frameLength > 0
        } catch { return false }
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
            if stream != nil {
                if !dayPaused { endDay("系统中断，请重新开启") }
            } else { stop() }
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
            let isTask = userInfo["isTask"] as? Bool == true
            Task { @MainActor [weak self] in self?.receiveReceipt(id, result: isTask ? .savedTask : .saved) }
        } else if let id = WatchVoiceRecording.discardedID(userInfo) {
            let empty = userInfo["noSpeech"] as? Bool == true
            Task { @MainActor [weak self] in self?.receiveReceipt(id, result: empty ? .noSpeech : .discarded) }
        } else if let feedback = WatchVoiceFeedback(metadata: userInfo) {
            Task { @MainActor [weak self] in self?.receive(feedback) }
        }
    }

    private func receive(_ feedback: WatchVoiceFeedback) {
        if let lastFeedback, feedback.updatedAt <= lastFeedback.updatedAt { return }
        lastFeedback = feedback
        if feedback.testUntil != nil, let recording { signal(.began, recording) }
        // Progress updates repeat historical receipts. Remember only
        // confirmed absences in this snapshot. Active takes and errors retry.
        let discarded = feedback.discarded ?? []
        reconciledIDs.formIntersection(feedback.saved + discarded)
        for id in feedback.saved where !reconciledIDs.contains(id) {
            let result: WatchVoiceStatus = feedback.savedTasks?.contains(id) == true ? .savedTask : .saved
            if receiveReceipt(id, result: result) { reconciledIDs.insert(id) }
        }
        for id in discarded where !reconciledIDs.contains(id) {
            let empty = feedback.noSpeech?.contains(id) == true
            if receiveReceipt(id, result: empty ? .noSpeech : .discarded) { reconciledIDs.insert(id) }
        }
        guard let id = latestStoppedID, recording == nil, !isStarting,
              status != .saved, status != .savedTask, status != .discarded, status != .noSpeech, status != .cleanupPending else { return }
        if feedback.transcribing == id {
            progressTimeout?.cancel()
            guard Date().timeIntervalSince(feedback.updatedAt) < 90 else {
                status = .awaitingResult
                return
            }
            status = .transcribing
            progressTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                guard let self, latestStoppedID == id, status == .transcribing else { return }
                // Missing a progress update does not undo iPhone's receipt.
                status = .awaitingResult
            }
        } else if feedback.needsAttention.contains(id) {
            progressTimeout?.cancel()
            status = .needsAttention
        } else if feedback.pending.contains(id) {
            progressTimeout?.cancel()
            status = .received
        }
    }

    @discardableResult
    private func receiveReceipt(_ id: UUID, result: WatchVoiceStatus) -> Bool {
        guard recording?.id != id else { return false }
        // fileExists also reports false while protected files are inaccessible.
        let accessible = access(spool.audio(for: id).path, F_OK) == 0
        let absent = !accessible && errno == ENOENT
        if absent && cleanup[id] == nil { return true }
        for transfer in connection.outstandingUserInfoTransfers
        where WatchVoiceRecording(metadata: transfer.userInfo)?.id == id { transfer.cancel() }
        for transfer in connection.outstandingFileTransfers
        where WatchVoiceRecording(metadata: transfer.file.metadata)?.id == id { transfer.cancel() }
        let current = latestStoppedID == id && recording == nil && !isStarting
        if current { progressTimeout?.cancel() }
        let outcome = cleanup[id] ?? result
        do {
            guard accessible || absent else { throw CocoaError(.fileReadNoPermission) }
            try spool.remove(id)
            cleanup[id] = nil
            recentTransfers.removeValue(forKey: id)
            lastWake.removeValue(forKey: id)
            if preferredWakeID == id { preferredWakeID = nil }
            if current { status = outcome }
            return true
        } catch {
            cleanup[id] = outcome
            scheduleRetry()
            if current { status = .cleanupPending }
            return false
        }
    }
}
