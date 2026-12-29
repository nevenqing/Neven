import Combine
import SwiftUI
import UIKit

@main
struct SuishouPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @StateObject private var store: CaptureStore
    @StateObject private var folderSync: CaptureFolderSync
    @StateObject private var shares = PhoneShareReceiver()
    @StateObject private var watchVoice: PhoneWatchVoiceInbox
    @Environment(\.scenePhase) private var scenePhase
    private let backgroundFlush = PhoneBackgroundFlush()

    init() {
        PhoneLiveSession.clearInterruptedSessions()
        let store = CaptureStore.phoneInbox
        NoteEnrichment.install(on: store)
        let sync = CaptureFolderSync(store: store)
        #if DOT_CLOUD
        PhoneAppDelegate.installCloudUpdates(sync)
        #endif
        store.recurringTaskTopic = { [weak sync] in sync?.browseCatalog?.topicID(for: $0) }
        _store = StateObject(wrappedValue: store)
        _folderSync = StateObject(wrappedValue: sync)
        TaskAlerts.shared.start(store, sync)
        PhoneDiaryVisits.shared.attach(sync)
        let watchVoice = PhoneWatchVoiceInbox(store: store, sync: sync)
        _watchVoice = StateObject(wrappedValue: watchVoice)
        PhoneRecordingActivity.shared.attach(watchVoice.dayLive, sync: sync)
    }

    var body: some Scene {
        WindowGroup {
            PhoneInboxView(store: store, folderSync: folderSync, watchVoice: watchVoice)
                .alert("有分享尚未保存", isPresented: Binding(
                    get: { shares.issue != nil }, set: { if !$0 { shares.issue = nil } }
                )) {
                    Button("重试") { Task { await shares.receive(in: store) } }
                    Button("稍后", role: .cancel) {}
                } message: { Text(shares.issue ?? "") }
                .task(id: scenePhase) {
                    if scenePhase == .active { await folderSync.runWhileOpen() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    folderSync.stopWatching()
                    backgroundFlush.request(folderSync)
                }
                // The editor can publish its final draft after UIKit's background notification.
                .onReceive(store.$records.dropFirst()) { _ in
                    if UIApplication.shared.applicationState == .background {
                        backgroundFlush.request(folderSync)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                    PhoneCaptureSource.observeClipboardCount()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    TaskAlerts.shared.foreground(phase == .active)
                    if phase == .active {
                        store.removeExpiredSnapshotsIfNeeded()
                        watchVoice.resumePending()
                        Task { await shares.receive(in: store) }
                    }
                }
        }
    }
}

@MainActor
private final class PhoneBackgroundFlush {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var job: Task<Void, Never>?

    func request(_ sync: CaptureFolderSync) {
        guard sync.folderName != nil, job == nil else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Save pending folder changes") { [weak self] in
            self?.job?.cancel()
            self?.finish()
        }
        // @Published emits before the store schedules its write. Start after that commit
        // and let the sync coordinator drain any changes arriving during the exchange.
        job = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await sync.flushPendingChanges()
            if !Task.isCancelled { finish() }
        }
    }

    private func finish() {
        job = nil
        guard identifier != .invalid else { return }
        let completed = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(completed)
    }
}

extension Capture {
    var phoneTitle: String {
        let value = category == .task ? taskDisplayTitle : (noteTitle ?? capturedNoteTitle ?? "")
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return link?.host ?? attachment?.title ?? "未命名" + category.label
    }

    var phoneBody: String { category == .task ? taskMarkdown ?? "" : noteBody }
}
