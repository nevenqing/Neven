import AVFoundation
import BackgroundTasks
import Speech
import SwiftUI
import UIKit
import WatchConnectivity

@MainActor
final class PhoneWatchVoiceInbox: NSObject, ObservableObject, WCSessionDelegate {
    static let processingIdentifier = "com.neven.suishouinbox.ios.watch-voice"

    @Published private(set) var pendingItems: [WatchVoiceRecording] = []
    @Published private(set) var activeID: UUID?
    var pendingCount: Int { pendingItems.count }
    @Published private(set) var status = "手表录音会自动存入笔记 · 待整理"
    @Published private(set) var isProcessing = false

    private let store: CaptureStore
    private let sync: CaptureFolderSync
    nonisolated private let spool = WatchVoiceSpool.local
    private let connection = WCSession.default
    private var job: Task<Bool, Never>?
    private var refreshRequested = false
    private var backgroundTime: UIBackgroundTaskIdentifier = .invalid

    private func finishBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        let identifier = backgroundTime
        backgroundTime = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    init(store: CaptureStore, sync: CaptureFolderSync) {
        self.store = store
        self.sync = sync
        super.init()
        if let data = UserDefaults.standard.data(forKey: retryKey),
           let prior = try? JSONDecoder().decode([UUID: Retry].self, from: data) {
            retries = prior
        }
        if let ids = UserDefaults.standard.stringArray(forKey: receiptsKey) {
            receiptIDs = ids.compactMap(UUID.init(uuidString:))
        } else {
            // Earlier versions removed the phone audio without keeping a receipt
            // ledger. Offer recent memo IDs once, never their text or filenames.
            receiptIDs = store.records.lazy.filter { $0.quickMemoText?.isEmpty == false }.prefix(64).map(\.id)
            saveReceiptIDs()
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingIdentifier, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self else { task.setTaskCompleted(success: false); return }
                await self.handleBackgroundTask(task)
            }
        }
        if WCSession.isSupported() {
            connection.delegate = self
            connection.activate()
        }
    }

    private struct Retry: Codable {
        let reason: String
        let after: Date
    }
    private let retryKey = "watchVoice.retries.v1"
    private let receiptsKey = "watchVoice.receipts.v1"
    private var retries: [UUID: Retry] = [:]
    private var receiptIDs: [UUID] = []
    private var lastFeedback: WatchVoiceFeedback?
    private var queriedIDs: [UUID] = []

    private var lastReport = ""

    // Aggregate diagnostics only. Never log audio, transcripts or recording identifiers.
    private func report(_ stage: String) {
        let state = "refresh=\(UIApplication.shared.backgroundRefreshStatus.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) active=\(connection.activationState.rawValue) watch=\(connection.isWatchAppInstalled) app=\(UIApplication.shared.applicationState.rawValue) pending=\(pendingCount) stage=\(stage)"
        guard lastReport != state else { return }
        try? state.write(to: URL.cachesDirectory.appendingPathComponent("voice-state.txt"), atomically: true, encoding: .utf8)
        lastReport = state
    }

    func issueLabel(for id: UUID) -> String {
        if store.hasProcessed(id) { return "已保存，等待清理" }
        if id == activeID { return "转写中" }
        guard let retry = retries[id] else { return "等待转写" }
        switch TranscriptionError(rawValue: retry.reason) {
        case .empty: return "未识别到文字"
        case .timeout: return "转写超时"
        case .unavailable: return "中文听写暂不可用"
        case .requiresUpdate: return "需更新 iOS"
        case .save: return "保存失败"
        case .connection: return "等待手表确认"
        case nil: return "转写未完成"
        }
    }

    func audioURL(for id: UUID) -> URL { spool.audio(for: id) }

    func retry(_ id: UUID) {
        guard job == nil, pendingItems.contains(where: { $0.id == id }) else { return }
        retries[id] = nil
        start(only: id)
    }

    func retryPending() {
        guard job == nil else { return }
        retries.removeAll()
        start()
    }

    func resumePending() { start() }

    private func refreshItems() {
        let items = Array(spool.pending().reversed())
        let ids = Set(items.map(\.id))
        retries = retries.filter { ids.contains($0.key) }
        pendingItems = items
        if let data = try? JSONEncoder().encode(retries), data != UserDefaults.standard.data(forKey: retryKey) {
            UserDefaults.standard.set(data, forKey: retryKey)
        }
    }

    private func start(only id: UUID? = nil) {
        guard job == nil else { refreshRequested = true; return }
        refreshItems()
        publishFeedback()
        guard !pendingItems.isEmpty else { report("idle"); return }
        scheduleRetry()
        guard pendingItems.contains(where: shouldAttempt) else {
            status = "原录音已保留"
            report("retained")
            return
        }
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "Transcribe Watch recording") { [weak self] in
            self?.job?.cancel()
            self?.finishBackgroundTime()
        }
        isProcessing = true
        job = Task {
            defer {
                self.job = nil
                isProcessing = false
                finishBackgroundTime()
            }
            var target = id
            var attempted = Set<UUID>()
            repeat {
                refreshRequested = false
                refreshItems()
                let batch = pendingItems.filter { entry in
                    (target == nil || target == entry.id) && !attempted.contains(entry.id) && shouldAttempt(entry)
                }
                let ready = batch.filter { store.hasProcessed($0.id) }
                let fresh = batch.filter { !store.hasProcessed($0.id) }
                for entry in ready + fresh {
                    if Task.isCancelled { break }
                    attempted.insert(entry.id)
                    await process(entry)
                    if refreshRequested { break }
                }
                await sync.flushPendingChanges()
                target = nil
            } while refreshRequested && !Task.isCancelled
            refreshItems()
            publishFeedback()
            if pendingItems.isEmpty {
                status = "文字已存入笔记 · 待整理"
                report("saved")
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingIdentifier)
            } else {
                status = "原录音已保留"
                report("retained")
            }
            return pendingItems.isEmpty
        }
    }

    private func shouldAttempt(_ entry: WatchVoiceRecording) -> Bool {
        store.hasProcessed(entry.id) || (retries[entry.id]?.after ?? .distantPast) <= Date()
    }

    private func process(_ recording: WatchVoiceRecording) async {
        let id = recording.id
        defer {
            activeID = nil
            refreshItems()
            publishFeedback()
        }
        do {
            try Task.checkCancellation()
            if !store.hasProcessed(id) {
                activeID = id
                status = "正在转写手表录音"
                publishFeedback()
                report("transcribing")
                #if NEVEN_PHONE
                let progress = PhoneLiveSession(.watch)
                progress.beginWork("正在转写手表录音")
                defer {
                    let saved = store.hasProcessed(id)
                    progress.finish(saved ? "已存入笔记" : "转写待重试", failed: !saved)
                }
                #endif
                let text = try await Self.transcribe(spool.audio(for: id))
                try Task.checkCancellation()
                let lines = text.split(separator: "\n", maxSplits: 1)
                if !store.hasProcessed(id) {
                    guard let title = lines.first,
                          store.add(text, id: id, capturedAt: recording.startedAt, kindOverride: .thought,
                                    formattedBody: (String(title), lines.count == 2 ? String(lines[1]) : ""),
                                    quickMemoText: text, origin: .watchVoice) != nil else { throw TranscriptionError.save }
                }
            }
            acknowledge(recording)
            try spool.remove(id)
            retries[id] = nil
        } catch is CancellationError where Task.isCancelled {
            report("interrupted")
        } catch {
            let reason = (error as? TranscriptionError)?.rawValue ?? "retry"
            retries[id] = Retry(reason: reason, after: Date().addingTimeInterval(reason == "empty" ? 900 : 60))
            report("retry-" + reason)
        }
    }

    private func saveReceiptIDs() {
        UserDefaults.standard.set(receiptIDs.map(\.uuidString), forKey: receiptsKey)
    }

    // Keep confirmations beyond the lifetime of the phone's audio. The watch
    // can request them again even after both apps restart or either is offline.
    private func acknowledge(_ recording: WatchVoiceRecording) {
        guard store.hasProcessed(recording.id) else { return }
        if !receiptIDs.contains(recording.id) {
            receiptIDs.insert(recording.id, at: 0)
            receiptIDs = Array(receiptIDs.prefix(128))
            saveReceiptIDs()
        }
        guard connection.activationState == .activated else { return }
        if !connection.outstandingUserInfoTransfers.contains(where: {
            WatchVoiceRecording.savedID($0.userInfo) == recording.id
        }) { connection.transferUserInfo(recording.receipt) }
        if connection.isReachable {
            connection.sendMessage(recording.receipt, replyHandler: nil, errorHandler: nil)
        }
    }

    private func publishFeedback(force: Bool = false) {
        guard connection.activationState == .activated else { return }
        var seen = Set<UUID>()
        let saved = (queriedIDs + receiptIDs).filter { seen.insert($0).inserted && store.hasProcessed($0) }
        let pending = pendingItems.map(\.id).filter { !store.hasProcessed($0) }
        let attention = pending.filter { retries[$0] != nil && $0 != activeID }
        if !force, let old = lastFeedback, old.saved == saved, old.pending == pending,
           old.needsAttention == attention, old.transcribing == activeID { return }
        let feedback = WatchVoiceFeedback(saved: saved, pending: pending, needsAttention: attention, transcribing: activeID)
        let payload = feedback.metadata
        guard !payload.isEmpty else { return }
        do {
            try connection.updateApplicationContext(payload)
            lastFeedback = feedback
        } catch { lastFeedback = nil }
        if connection.isReachable {
            connection.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    private func reconcileWatch() {
        guard connection.activationState == .activated else { return }
        queriedIDs = WatchVoiceQuery(metadata: connection.receivedApplicationContext)?.ids ?? []
        refreshItems()
        publishFeedback(force: true)
    }

    private func scheduleRetry() {
        let request = BGProcessingTaskRequest(identifier: Self.processingIdentifier)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handleBackgroundTask(_ task: BGTask) async {
        resumePending()
        let pendingJob = job
        task.expirationHandler = { pendingJob?.cancel() }
        let succeeded = await pendingJob?.value ?? true
        task.setTaskCompleted(success: succeeded)
    }

    private enum TranscriptionError: String, LocalizedError {
        case requiresUpdate, unavailable, empty, timeout, save, connection

        var errorDescription: String? {
            switch self {
            case .requiresUpdate: "请更新到 iOS 26 或以上以转写，录音已保留"
            case .unavailable: "中文听写暂不可用，录音已保留"
            case .empty: "未识别到文字，录音已保留"
            case .timeout: "转写超时，录音已保留，稍后重试"
            case .save: "文字保存失败，录音已保留"
            case .connection: "文字已保存，等待通知手表"
            }
        }
    }

    static func transcribePhoneRecording(_ url: URL) async throws -> String {
        try await transcribe(url)
    }

    private static func transcribe(_ url: URL) async throws -> String {
        guard #available(iOS 26.0, *) else { throw TranscriptionError.requiresUpdate }
        // A stalled speech service must not monopolize every background window.
        // The worker can only return text. Saving and acknowledging remain with
        // the queue owner, even when a late result races a timeout.
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / max(1, file.fileFormat.sampleRate)
        let (stream, result) = AsyncThrowingStream<String, Error>.makeStream()
        let worker = Task {
            do {
                result.yield(try await recognize(url))
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(max(20, seconds * 1.5))) } catch { return }
            result.finish(throwing: TranscriptionError.timeout)
        }
        defer { timeout.cancel(); worker.cancel() }
        for try await text in stream {
            try Task.checkCancellation()
            return text
        }
        throw CancellationError()
    }

    @available(iOS 26.0, *)
    private static func recognize(_ url: URL) async throws -> String {
        let mandarin = Locale(identifier: "zh-CN")
        if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: mandarin), SpeechTranscriber.isAvailable {
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            do {
                return try await transcribe(url, using: transcriber, results: transcriber.results) { String($0.text.characters) }
            } catch {
                try Task.checkCancellation()
                // The on-device dictation model can still be available when the
                // preferred speech model fails to analyze an individual file.
                if (error as? TranscriptionError) == .empty { throw error }
            }
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: mandarin) else {
            throw TranscriptionError.unavailable
        }
        let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
        return try await transcribe(url, using: transcriber, results: transcriber.results) { String($0.text.characters) }
    }

    @available(iOS 26.0, *)
    private static func transcribe<Results: AsyncSequence & Sendable>(
        _ url: URL, using module: any SpeechModule, results: Results,
        text: @escaping @Sendable (Results.Element) -> String
    ) async throws -> String where Results.Element: SpeechModuleResult & Sendable {
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [module])
        let transcript = Task {
            var output = ""
            for try await result in results where result.isFinal {
                try Task.checkCancellation()
                output += text(result)
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { transcript.cancel() }
        let output = try await withTaskCancellationHandler {
            do {
                guard let end = try await analyzer.analyzeSequence(from: file) else { throw TranscriptionError.empty }
                try await analyzer.finalizeAndFinish(through: end)
                return try await transcript.value
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            transcript.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        guard !output.isEmpty else { throw TranscriptionError.empty }
        return output
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in
            self?.reconcileWatch()
            self?.resumePending()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.reconcileWatch() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { Task { @MainActor [weak self] in self?.reconcileWatch() } }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let query = WatchVoiceQuery(metadata: applicationContext) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            queriedIDs = query.ids
            refreshItems()
            publishFeedback(force: true)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        self.session(session, didReceiveMessage: userInfo)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let entry = WatchVoiceRecording(metadata: message) else { return }
        let audio = message["audio"] as? Data
        Task { @MainActor [weak self] in
            guard let self else { return }
            if store.hasProcessed(entry.id) {
                acknowledge(entry)
                publishFeedback()
            } else if let audio, !audio.isEmpty, audio.count <= 60 * 1024 {
                do {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try audio.write(to: tmp, options: .atomic)
                    try spool.receive(entry, from: tmp)
                } catch { status = "等待接收完整录音" }
            }
            resumePending()
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let recording = WatchVoiceRecording(metadata: file.metadata) else { return }
        do {
            // WatchConnectivity removes its temporary URL when this method returns.
            try spool.receive(recording, from: file.fileURL)
            Task { @MainActor [weak self] in self?.resumePending() }
        } catch {
            Task { @MainActor [weak self] in self?.status = "接收失败，原录音仍在手表" }
        }
    }
}
