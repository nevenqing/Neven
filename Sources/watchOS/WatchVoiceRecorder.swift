import AVFoundation
import Darwin
import Foundation
import SwiftUI
import WatchConnectivity
import WatchKit
import OSLog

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
    private var latestStoppedID: UUID?
    private var recentTransfers: [UUID: Date] = [:]
    private var lastWake: [UUID: Date] = [:]
    private var lastFeedback: WatchVoiceFeedback?
    private var reconciledIDs = Set<UUID>()
    // Keep the terminal result with any failed deletion. Retrying that
    // deletion must not turn a discarded take into a successful note.
    private var cleanup: [UUID: WatchVoiceStatus] = [:]
    private var progressTimeout: Task<Void, Never>?

    // Visible controls and the face share a single recorder. A repeated face tap
    // reveals the active take, never stops it or resumes a deliberately paused day.
    func startFromFace() {
        guard !isStarting, startedAt == nil, markedClip == nil, !dayPaused else { return }
        if dayStartedAt == nil { begin() } else { toggleMark() }
    }

    @Published private(set) var todayCount: Int?
    private var countDate = Date.distantPast
    private var counter = WatchDayCounter()
    private var lastCheckpoint = Date.distantPast
    var currentCount: Int? { Calendar.current.isDateInToday(countDate) ? todayCount : nil }

    func todaySeconds(at now: Date) -> Int {
        var current = counter
        if let sessionID, dayStartedAt != nil { current.update(sessionID, elapsed: dayElapsed, at: now) }
        return Calendar.current.isDate(current.at, inSameDayAs: now) ? Int(current.seconds) : 0
    }

    private func updateFace() {
        #if os(watchOS)
        let now = Date()
        if let sessionID, dayStartedAt != nil {
            counter.update(sessionID, elapsed: dayElapsed, at: now)
            UserDefaults.standard.set(try? JSONEncoder().encode(counter), forKey: "watch.day.counter")
        }
        lastCheckpoint = now
        WatchFaceBridge.update(.init(day: dayStartedAt == nil ? .idle : dayPaused ? .paused : .active,
                                     quick: startedAt != nil && !isPaused || markedClip != nil,
                                     count: currentCount, date: now))
        #endif
    }

    func loadReview(_ request: WatchReviewRequest) async -> WatchReviewPage? {
        // A cold launch can race activation of the watch session.
        for _ in 0..<12 {
            if connection.activationState == .activated && connection.isReachable { break }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return nil }
        }
        guard !Task.isCancelled, connection.activationState == .activated, connection.isReachable else { return nil }
        // A missing phone reply should not leave a spinner on the wrist for a minute.
        let replies = AsyncStream<WatchReviewPage> { continuation in
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                continuation.finish()
            }
            continuation.onTermination = { _ in timeout.cancel() }
            connection.sendMessage(request.metadata, replyHandler: {
                if let page = WatchReviewPage.decode($0) { continuation.yield(page) }
                continuation.finish()
            }, errorHandler: { _ in continuation.finish() })
        }
        var iterator = replies.makeAsyncIterator()
        let page = await iterator.next()
        if let page, page.date >= countDate {
            countDate = page.date
            if todayCount != page.count { todayCount = page.count }
            updateFace()
        }
        return page
    }

    override init() {
        super.init()
        #if os(watchOS)
        if let data = UserDefaults.standard.data(forKey: "watch.day.counter"),
           let saved = try? JSONDecoder().decode(WatchDayCounter.self, from: data) { counter = saved }
        let prior = WatchFaceBridge.readStatus()
        todayCount = prior.count
        countDate = prior.date
        updateFace()
        #endif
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
    private var sessionID: UUID?
    var dayElapsed: TimeInterval { stream?.stats.seconds ?? 0 }

    // State is independent of both the quick-capture progress and terminal
    // receipts. An interactive command can only target this exact session.
    private var lastDay: WatchDayState?
    private var phaseID = UUID()
    private var lastInvitation: UUID?
    private var fetching: WatchDayInvitation?
    private var lastControl = Date.distantPast
    private var lastSubscription = Date.distantPast
    private var listeningUntil = Date.distantPast
    private let previewLog = Logger(subsystem: "com.neven.suishouinbox", category: "DayPreview")
    private var previewID: UUID?
    private var failedSession: UUID?
    private var sendFailures = 0
    private var flights: [UUID: Date] = [:]

    private var limited: Bool {
        let battery = WKInterfaceDevice.current().batteryLevel
        return (battery >= 0 && battery <= 0.20) || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func state(ended: Bool = false) -> WatchDayState? {
        guard let sessionID, let dayStartedAt else { return lastDay }
        return .init(session: sessionID, start: dayStartedAt, elapsed: dayElapsed,
                     phase: ended ? .ended : dayPaused ? .paused : markedClip == nil ? .recording : .marked,
                     limited: limited, previewUnavailable: failedSession == sessionID, markID: markedClip?.id,
                     phaseID: phaseID)
    }

    private func publishDay(ended: Bool = false, interactiveOnly: Bool = false) {
        guard let value = state(ended: ended) else { return }
        lastDay = value
        if !interactiveOnly { updateFace() }
        if value.phase != .recording || value.limited { leavePreview() }
        guard connection.activationState == .activated else { return }
        if !interactiveOnly {
            var payload = connection.applicationContext
            payload.merge(value.metadata) { _, new in new }
            try? connection.updateApplicationContext(payload)
        }
        if connection.isReachable {
            connection.sendMessage(value.metadata, replyHandler: nil) { _ in }
        }
    }

    private func dayLinkChanged() {
        guard connection.activationState == .activated else { return }
        // An interrupted previous process has no live engine.
        if sessionID == nil, lastDay == nil, let prior = WatchDayState.decode(connection.applicationContext), prior.active {
            lastDay = .init(session: prior.session, start: prior.start, elapsed: prior.elapsed, phase: .ended, limited: false)
        }
        if !connection.isReachable { leavePreview() }
        if dayStartedAt != nil || lastDay != nil { publishDay() }
        handleDayContext(connection.receivedApplicationContext)
    }

    private func handleDayContext(_ context: [String: Any]) {
        if let request = WatchDayRequest.decode(context), request.action.subscription {
            handleDay(request)
        }
        // No stored control is executed. Ask the phone for the exact pending
        // request once, without starting a microphone stream or a polling loop.
        guard let invitation = WatchDayInvitation.decode(context),
              sessionID == invitation.session, dayStartedAt != nil,
              connection.isReachable, lastInvitation != invitation.id,
              invitation.sent > lastControl else { return }
        lastInvitation = invitation.id
        fetching = invitation
        connection.sendMessage(invitation.metadata, replyHandler: { [weak self] reply in
            let request = WatchDayRequest.decode(reply)
            Task { @MainActor [weak self] in
                guard let self, self.fetching == invitation else { return }
                self.fetching = nil
                guard let request, request.invitation == invitation else { return }
                self.handleDay(request)
            }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.fetching == invitation else { return }
                self.fetching = nil
            }
        })
    }

    private func leavePreview() {
        guard listeningUntil != .distantPast else { return }
        previewLog.notice("Watch preview off")
        listeningUntil = .distantPast
        previewID = nil
        stream?.preview(until: .distantPast, send: nil)
        flights.removeAll()
    }

    private func handleDay(_ request: WatchDayRequest) {
        guard let current = state(), current.session == request.session else { return }
        let latest = request.action.subscription ? lastSubscription : lastControl
        guard request.accepts(current, after: latest, now: Date()) else {
            if !request.action.subscription && request.sent > latest { publishDay(interactiveOnly: true) }
            return
        }
        // Allow a still-valid context to be picked up when reachability returns.
        if request.action == .listen && !connection.isReachable { leavePreview(); return }
        if request.action.subscription { lastSubscription = request.sent }
        else if request.action != .status {
            lastControl = request.sent
            let foreground = WKApplication.shared().applicationState == .active
            previewLog.notice("Control \(request.action.rawValue, privacy: .public) foreground=\(foreground, privacy: .public)")
        }
        switch request.action {
        case .pause, .resume: toggleDayPause()
        case .beginMark, .saveMark: toggleMark()
        case .stop: endDay()
        case .status: publishDay(interactiveOnly: true)
        case .leave: leavePreview()
        case .listen:
            guard current.phase == .recording, !current.limited, current.previewUnavailable != true else {
                leavePreview()
                publishDay(interactiveOnly: true)
                return
            }
            if previewID != request.previewID || listeningUntil <= Date() { leavePreview() }
            let first = listeningUntil == .distantPast
            if first {
                previewLog.notice("Watch preview on")
                sendFailures = 0
                previewID = request.previewID
            }
            listeningUntil = request.expires
            stream?.preview(until: request.expires) { [weak self] entry, offset, data in
                let packet = WatchDayPacket(session: request.session, clip: entry.id,
                                            start: entry.startedAt, offset: offset, bytes: data, previewID: request.previewID)
                Task { @MainActor [weak self] in self?.sendPreview(packet) }
            }
            if first { publishDay(interactiveOnly: true) }
        }
    }

    private func blockPreview() {
        failedSession = sessionID
        leavePreview()
        previewLog.error("Watch preview unavailable. Archive continues")
        publishDay()
    }

    private func sendPreview(_ packet: WatchDayPacket) {
        guard sessionID == packet.session, packet.previewID == previewID, dayStartedAt != nil, !dayPaused, markedClip == nil,
              Date() < listeningUntil else { return }
        guard connection.isReachable, !limited else { leavePreview(); return }
        // No retry queue for preview bytes. Missing words are repaired by
        // the complete original clip, including after a connection loss.
        let time = Date()
        let previous = flights.count
        flights = flights.filter { time.timeIntervalSince($0.value) < 6 }
        sendFailures += previous - flights.count
        // Only a codec failure is permanent. After a transient radio failure,
        // wait for a fresh phone lease instead of disabling the whole day.
        guard !packet.bytes.isEmpty else { blockPreview(); return }
        guard sendFailures < 3 else { leavePreview(); return }
        guard flights.count < 2 else { return }
        let id = UUID()
        flights[id] = time
        connection.sendMessage(packet.metadata, replyHandler: { [weak self] reply in
            let watching = reply["watching"] as? Bool == true
            let control = WatchDayRequest.decode(reply)
            Task { @MainActor in
                guard let self, self.flights.removeValue(forKey: id) != nil else { return }
                self.sendFailures = 0
                if let control, control.session == packet.session, control.invitation != nil {
                    self.handleDay(control)
                }
                if !watching && self.lastSubscription <= time { self.leavePreview() }
            }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.flights.removeValue(forKey: id) != nil else { return }
                self.sendFailures += 1
                if self.sendFailures >= 3 { self.leavePreview() }
            }
        })
    }

    func begin() { start(allDay: false) }
    func beginDay() { start(allDay: true) }

    private func start(allDay: Bool) {
        guard stream == nil, !isStarting else { return }
        isStarting = true
        dayMessage = nil
        latestStoppedID = nil
        progressTimeout?.cancel()
        status = .ready
        Task { [self] in
            defer { isStarting = false }
            guard await AVAudioApplication.requestRecordPermission() else {
                if !allDay { signal(.denied, WatchVoiceRecording()) }
                status = .microphoneDenied
                return
            }
            let state = WKApplication.shared().applicationState
            guard allDay ? state == .active : state != .background else { return }
            let session = AVAudioSession.sharedInstance()
            let token = UUID()
            let audio = WatchDayStream(spool: spool) { [weak self] clip in
                Task { @MainActor in self?.completedSegment(clip) }
            } failed: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionID == token else { return }
                    self.interruptSession("写入失败，请检查空间")
                }
            }
            let single = allDay ? nil : WatchVoiceRecording()
            do {
                try session.setCategory(.record, mode: .default)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try session.setActive(true)
                // Select the file destination before the very first input buffer.
                if let single { audio.mark(single) }
                try audio.start()
            } catch {
                try? session.setActive(false)
                if let single { signal(.failed, single) }
                status = .failedToStart
                return
            }
            sessionID = token
            stream = audio
            resumedAt = Date()
            if let single { showSingle(single) } else { showDay() }
            WKInterfaceDevice.current().play(.start)
            monitorInput(token)
        }
    }

    private func monitorInput(_ token: UUID) {
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, sessionID == token, let stream else { return }
                if !isPaused && !dayPaused && Date().timeIntervalSince(max(resumedAt, stream.stats.lastInput)) > 12 {
                    interruptSession("麦克风中断，请重新开启")
                    return
                }
                if Date().timeIntervalSince(lastCheckpoint) > 240 { updateFace() }
                guard dayStartedAt != nil else { continue }
                let battery = WKInterfaceDevice.current().batteryLevel
                if listeningUntil <= Date() { leavePreview() }
                if lastDay?.limited != limited { publishDay() }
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

    private func interruptSession(_ message: String) {
        if dayStartedAt != nil { endDay(message) }
        else {
            stop()
            dayMessage = message
        }
    }

    private func showDay(start: Date = Date()) {
        recording = nil
        startedAt = nil
        dayStartedAt = start
        phaseID = UUID()
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        publishDay()
    }

    private func showSingle(_ clip: WatchVoiceRecording) {
        recording = clip
        startedAt = clip.startedAt
        updateFace()
        signal(.began, clip)
    }

    func switchToDay(from start: Date) throws {
        guard let stream, let clip = recording, clip.startedAt == start,
              !isPaused, !isStarting, WKApplication.shared().applicationState == .active else { return }
        try stream.promoteToDay(clip)
        showDay(start: clip.startedAt)
        // End any phone setup trial without advertising a transferable quick capture.
        if reportedStart == clip.id { signal(.cancelled, clip) }
    }

    private func awaitTransfer(_ clip: WatchVoiceRecording) {
        latestStoppedID = clip.id
        preferredWakeID = clip.id
        status = .awaitingRead
        signal(.ended, clip)
    }

    func toggleMark() {
        guard let stream, dayStartedAt != nil else { return }
        if let clip = markedClip {
            phaseID = UUID()
            markedClip = nil
            stream.mark(nil)
            awaitTransfer(clip)
            publishDay()
            WKInterfaceDevice.current().play(.stop)
        } else if !dayPaused {
            let clip = WatchVoiceRecording()
            progressTimeout?.cancel()
            latestStoppedID = nil
            status = .ready
            stream.mark(clip)
            phaseID = UUID()
            markedClip = clip
            publishDay()
            signal(.began, clip)
            WKInterfaceDevice.current().play(.start)
        }
    }

    private func completedSegment(_ clip: WatchVoiceRecording) {
        if !clip.isAmbient, !FileManager.default.fileExists(atPath: spool.audio(for: clip.id).path) {
            if latestStoppedID == clip.id && status == .awaitingRead {
                status = .noSpeech
                signal(.empty, clip)
            }
            return
        }
        deliverPending()
    }

    func toggleDayPause() {
        guard let stream, dayStartedAt != nil, markedClip == nil else { return }
        phaseID = UUID()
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
        publishDay()
    }

    func endDay(_ message: String = "全天记录已结束") {
        guard dayStartedAt != nil else { return }
        if markedClip != nil { toggleMark() }
        publishDay(ended: true)
        finishSession()
        dayMessage = message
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

    var elapsed: TimeInterval { stream?.stats.seconds ?? 0 }

    func level() -> Double {
        guard let stream, !isPaused, !dayPaused else { return 0 }
        let level = stream.stats.level
        return level.isFinite ? min(1, max(0, level)) : 0
    }

    func pause() {
        guard let stream, recording != nil, !isPaused else { return }
        stream.pause()
        isPaused = true
        updateFace()
    }

    @discardableResult
    func resume() -> Bool {
        guard let stream, isPaused else { return false }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try stream.resume()
            resumedAt = Date()
            isPaused = false
            updateFace()
            return true
        } catch {
            return false
        }
    }

    private func finishSession(discarding: Bool = false) {
        monitor?.cancel()
        fetching = nil
        sessionID = nil
        if dayStartedAt != nil { WKInterfaceDevice.current().isBatteryMonitoringEnabled = false }
        stream?.stop(discarding: discarding)
        stream = nil
        recording = nil
        startedAt = nil
        isPaused = false
        dayStartedAt = nil
        dayPaused = false
        updateFace()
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
        finishSession(discarding: true)
        latestStoppedID = nil
        signal(.cancelled, entry)
        status = .discarded
        return true
    }

    func stop() {
        guard let entry = recording, let audio = stream else { return }
        finishSession()
        // The file may still be finalizing or temporarily protected. A failed
        // read does not prove the recording is empty.
        let fileSize = try? spool.audio(for: entry.id).resourceValues(forKeys: [.fileSizeKey]).fileSize
        if fileSize == 0 || (audio.stats.seconds == 0 && fileSize == nil) {
            try? spool.remove(entry.id)
            signal(.empty, entry)
            status = .noSpeech
            return
        }
        awaitTransfer(entry)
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
            if previous != query.ids {
                var payload = query.metadata
                if let value = state() {
                    lastDay = value
                    payload.merge(value.metadata) { _, new in new }
                }
                try? connection.updateApplicationContext(payload)
            }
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
            // Piggyback on archive delivery. Never poll the watch or start
            // the preview encoder for an icon, a timer or a Live Activity.
            var metadata = entry.metadata
            if entry.isAmbient, let report = state(), report.active, entry.startedAt >= report.start {
                metadata.merge(report.metadata) { _, new in new }
            }
            connection.transferFile(spool.audio(for: entry.id), metadata: metadata)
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
            if connection.activationState == .activated, !connection.hasContentPending {
                handleDayContext(connection.receivedApplicationContext)
                if fetching?.expires ?? .distantPast <= Date() { break }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        deliverPending()
    }

    @objc nonisolated private func interrupted(_ notification: Notification) {
        guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor [weak self] in
            // A paused take may be awaiting a discard decision. Do not send it.
            guard let self, !isPaused else { return }
            if dayStartedAt != nil {
                if !dayPaused { endDay("系统中断，请重新开启") }
            } else { stop() }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in self?.dayLinkChanged(); self?.deliverPending() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.dayLinkChanged(); self?.deliverPending() }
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
        if let request = WatchDayRequest.decode(message) {
            Task { @MainActor [weak self] in self?.handleDay(request) }
            return
        }
        self.session(session, didReceiveUserInfo: message)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor [weak self] in self?.handleDayContext(applicationContext) }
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
        if let count = feedback.todayCount, feedback.updatedAt >= countDate {
            let previous = currentCount
            countDate = feedback.updatedAt
            if todayCount != count { todayCount = count }
            if previous != currentCount { updateFace() }
        }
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
