import AppKit
import OSLog
import Combine
import SwiftUI

struct InboxNavigationRequest: Equatable {
    enum Target: Equatable { case all, journal, task(UUID), record(UUID) }
    var id = UUID()
    let target: Target
}

@main
struct SuishouMacApp: App {
    @NSApplicationDelegateAdaptor private var reopenHandler: InboxReopenHandler
    @StateObject private var store: CaptureStore
    @StateObject private var folderSync: CaptureFolderSync
    private let lateDiaryChanges: AnyCancellable
    private let journalChanges: AnyCancellable
    @StateObject private var classifications: InboxClassificationStore
    @StateObject private var selectionCapture: SelectionCapture
    @StateObject private var quickCapture: QuickCaptureController
    @StateObject private var feishuInbox: FeishuInbox
    @StateObject private var clipboardShelf: ClipboardShelfController
    @StateObject private var detailSession: InboxDetailSession
    @StateObject private var audioTranscription: AutomaticAudioTranscription
    @State private var weekRequest: UUID?
    @State private var inboxRequest: InboxNavigationRequest?
    @AppStorage("suishou.followSystemAppearance") private var followsSystemAppearance = true

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent(NevenStorage.folder, isDirectory: true)
        WorkspaceConfiguration.prepareInstallation(hasLocalData: FileManager.default.fileExists(atPath: directory.path))
        let store = CaptureStore()
        NoteEnrichment.install(on: store)
        SnipController.shared.storeScreenshot = { [weak store] destination, data in
            guard let store else { throw SnipError("存储尚未就绪，请重试。") }
            let category: CaptureCategory = switch destination {
            case .task: .task
            case .collection: .collection
            case .note: .idea
            }
            let title = "截图 " + Date.now.formatted(date: .numeric, time: .standard)
            guard store.add(title, kindOverride: category.kind(for: title, hasAttachment: true),
                            attachment: .image(data), inferDueDate: false) != nil else {
                throw SnipError(store.errorMessage ?? "截图存入失败，请重试。")
            }
        }
        let history = store.localDirectory.appendingPathComponent("Clipboard/history.json")
        let shelf = ClipboardShelfController(store: ClipboardStore(storageURL: history), inbox: store)
        let classifications = InboxClassificationStore(directory: store.localDirectory)
        JournalDocumentStore.shared.localRecords = { [weak store] in store?.readableRecords }
        JournalDocumentStore.shared.localSection = { [weak classifications] record in
            guard let classifications, let topic = classifications.topicID(for: record) else { return nil }
            let title = classifications.title(in: record.category, selection: topic)
            return JournalSection.allCases.first { title.hasSuffix($0.rawValue) }
        }
        classifications.separateImportedTaskHistory(records: store.records)
        store.recurringTaskTopic = { [weak classifications] task in classifications?.topicID(for: task) }
        let capture = QuickCaptureController(store: store, classifications: classifications)
        let detail = InboxDetailSession()
        _detailSession = StateObject(wrappedValue: detail)
        if WorkspaceConfiguration.current.allowsPersonalConnections {
            let bridge = NowDotRecords(store:store, folders:classifications)
            bridge.flush = detail.flushRecord
            bridge.diary = {
                let journal = JournalDocumentStore.shared
                return journal.days.keys.sorted(by: >).flatMap { day -> [NowDotDiaryLine] in
                    guard let page = journal.days[day], !journal.unsavedDays.contains(day) else { return [] }
                    return JournalItem.chronological(page.items).compactMap { item in
                        guard !item.sentence.isEmpty, !item.evidence.contains(where: { $0.localOnly == true }) else { return nil }
                        return NowDotDiaryLine(day:day, section:item.section.rawValue, time:item.timeLabel ?? "", text:item.sentence)
                    }
                }
            }
            NowDotBridge.shared.start(bridge)
        }
        _audioTranscription = StateObject(wrappedValue: AutomaticAudioTranscription(store: store, detailSession: detail))
        _classifications = StateObject(wrappedValue: classifications)
        capture.beforeShowing = { [weak shelf] in shelf?.dismissForInbox() }
        _store = StateObject(wrappedValue: store)
        let diarySync = CaptureFolderSync(store: store, localBrowseCatalog: {
            var catalog = classifications.browseCatalog
            let calendars = DiaryCalendarCoordinator.shared
            catalog.calendarChoice = calendars.choice.changed == .distantPast ? nil : calendars.choice
            if calendars.choice.provider == .feishu {
                catalog.calendarBooks = calendars.books
                catalog.calendarIssue = calendars.issue
            }
            let journal = JournalDocumentStore.shared
            let receipts = Set(journal.days.flatMap { day, page in
                journal.unsavedDays.contains(day) ? [] : Array(page.acceptedMobileEntries ?? [])
            })
            if !receipts.isEmpty { catalog.diaryReceipts = receipts }
            let removals = journal.days.compactMapValues(\.removedIDs)
            if !removals.isEmpty { catalog.diaryRemovals = removals }
            let statuses = journal.days.compactMapValues(\.visibleStatus)
            if !statuses.isEmpty { catalog.diaryStatus = statuses }
            catalog.diary = journal.days.mapValues { day in
                func lines(_ items: [JournalItem], supplemental: Bool) -> [CaptureBrowseCatalog.DiaryLine] {
                    JournalItem.chronological(items).compactMap { item in
                        guard !item.sentence.isEmpty else { return nil }
                        return .init(id: item.id, time: item.timeLabel, section: item.section.rawValue,
                                     sentence: item.sentence, sources: Set(item.evidence.map { $0.source.rawValue }).sorted(),
                                     supplemental: supplemental, sourceMethods: supplemental ? nil : FlowStatistics.journalMethods(item.evidence),
                                     suggestedTask: item.suggestedTask, visit: item.visit, display: day.displayChoices?[item.id])
                    }
                }
                return lines(day.timelineItems, supplemental: false) + lines(day.pending, supplemental: true)
            }
            return catalog
        }, applyOrder: classifications.applySidebarOrders, applyMobileTopics: classifications.applyMobileTopics)
        diarySync.acceptSidebar = classifications.acceptSidebar
        diarySync.acceptDiary = { addition in
            if let display = addition.display {
                guard addition.removedLine == nil, addition.sentence.isEmpty, addition.source == nil else { return false }
                return JournalDocumentStore.shared.setDisplay(display, day: addition.day, receipt: addition.id)
            }
            if let id = addition.removedLine {
                guard addition == .removal(day: addition.day, id: id) else { return false }
                return JournalDocumentStore.shared.removeEntry(id, day: addition.day, receipt: addition.id)
            }
            return JournalDocumentStore.shared.acceptMobileEntry(addition.id, day: addition.day, section: addition.section,
                                                          minute: addition.minute, text: addition.sentence, source: addition.source,
                                                          suggestedTask: addition.suggestedTask, visit: addition.visit)
        }
        _folderSync = StateObject(wrappedValue: diarySync)
        TaskAlerts.shared.start(store, diarySync)
        DiaryCalendarCoordinator.shared.start(diarySync)
        // Keep publishing generated days even when the user has closed the main window.
        journalChanges = JournalDocumentStore.shared.$days.dropFirst().sink { [weak diarySync] _ in
            diarySync?.schedule()
        }
        lateDiaryChanges = store.$records.map { _ in () }.debounce(for: .seconds(3), scheduler: RunLoop.main).sink {
            Task { await WeChatJournalSchedule.shared.supplementDelayedCaptures() }
        }
        _selectionCapture = StateObject(wrappedValue: SelectionCapture(present: capture.showSelection))
        _quickCapture = StateObject(wrappedValue: capture)
        _feishuInbox = StateObject(wrappedValue: FeishuInbox(store: store))
        _clipboardShelf = StateObject(wrappedValue: shelf)
    }

    var body: some Scene {
        Window("括号清单", id: "inbox") {
            InboxView(
                store: store,
                quickCapture: quickCapture,
                classifications: classifications,
                audioTranscription: audioTranscription,
                detailSession: detailSession,
                clipboardStore: clipboardShelf.clipboardStore,
                openClipboardHistory: clipboardShelf.show,
                weekRequest: $weekRequest,
                inboxRequest: $inboxRequest,
                folderSync: folderSync,
                onDockModuleChange: reopenHandler.dockController.select
            )
                .frame(minWidth: 490, minHeight: 460)
                .modifier(InboxWindowActions(
                    handler: reopenHandler,
                    folderSync: folderSync,
                    store: store,
                    quickCapture: quickCapture,
                    clipboardShelf: clipboardShelf,
                    selectWeek: { weekRequest = UUID() },
                    navigate: { inboxRequest = InboxNavigationRequest(target: $0) }
                ))
                .onAppear {
                    reopenHandler.dismissShelf = { [weak shelf = clipboardShelf] in shelf?.dismissForInbox() }
                    TaskAlerts.shared.foreground(true)
                    setAppearance(followsSystemAppearance)
                    quickCapture.registerShortcut(NativeShortcutAction.quick.saved)
                    clipboardShelf.start(shortcut: NativeShortcutAction.clipboard.saved)
                    selectionCapture.start()
                    SnipController.shared.start()
                    if WorkspaceConfiguration.current.allowsPersonalConnections { feishuInbox.start() }
                    store.removeExpiredSnapshotsIfNeeded()
                    if let batch = classifications.latestIdeaSort, batch.pendingAudio == true {
                        if store.applyIdeaSortAudio(batch.audio) {
                            classifications.finishIdeaSort(batch)
                        } else {
                            _ = classifications.undoIdeaSort(batch)
                        }
                    }
                    audioTranscription.start()
                }
                .onReceive(TaskAlerts.shared.$route.compactMap { $0 }) { id in
                    TaskAlerts.shared.consumeRoute()
                    guard store.records.contains(where: { $0.id == id }) else { return }
                    inboxRequest = InboxNavigationRequest(target: .record(id))
                    reopenHandler.openInbox?()
                }
                .onOpenURL { url in
                    #if BRACKET_PUBLIC_CN
                    let scheme = PublicEdition.macScheme
                    #else
                    let scheme = "nowdot"
                    #endif
                    guard url.scheme == scheme, url.host == "record",
                          let id = UUID(uuidString:url.lastPathComponent),
                          store.records.contains(where: { $0.id == id }) else { return }
                    inboxRequest = InboxNavigationRequest(target:.record(id))
                    reopenHandler.openInbox?()
                }
                .task { await folderSync.runWhileOpen() }
                .onReceive(classifications.objectWillChange) { _ in folderSync.schedule() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    TaskAlerts.shared.foreground(true)
                    classifications.sync()
                    store.removeExpiredSnapshotsIfNeeded()
                    folderSync.syncNow()
                    audioTranscription.resumeAfterPermissionChange()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
                    guard let window = event.object as? NSWindow, !(window is NSPanel) else { return }
                    clipboardShelf.dismissForInbox()
                }
        }
        .defaultSize(width: 900, height: 630)
        .windowStyle(.hiddenTitleBar)
        .commands {
            InboxFileCommands(quickCapture: quickCapture, store: store)
            CommandGroup(after: .newItem) {
                SnipFileCommands()
            }

        }

        Settings {
            WorkspaceSettings(sync: folderSync, quick: quickCapture,
                              clipboard: clipboardShelf, selection: selectionCapture,
                              followsSystemAppearance: $followsSystemAppearance)
                .onChange(of: followsSystemAppearance) { _, follow in setAppearance(follow) }
        }
    }

    private func setAppearance(_ followsSystem: Bool) {
        NSApp.appearance = followsSystem ? nil : NSAppearance(named: .aqua)
    }

    static let menuBarMark = SuishouBrand.menuMark
}

private struct InboxNewRecordFocus: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var newInboxRecord: (() -> Void)? {
        get { self[InboxNewRecordFocus.self] }
        set { self[InboxNewRecordFocus.self] = newValue }
    }
}

private struct InboxFileCommands: Commands {
    @FocusedValue(\.newInboxRecord) private var newInboxRecord
    let quickCapture: QuickCaptureController
    let store: CaptureStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(newInboxRecord == nil ? NativeShortcutAction.quick.title : "新建记录") {
                // A sheet can temporarily own the focused scene; keep its unfinished edit in place.
                guard NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil,
                      NSApp.keyWindow?.attachedSheet == nil else { return }
                if let newInboxRecord { newInboxRecord() } else { quickCapture.show() }
            }
            .keyboardShortcut("n", modifiers: .command)
            Divider()
            Button("导入 flomo 笔记…") { FlomoImport.present(for: store) }
        }
    }
}

@MainActor
private final class InboxReopenHandler: NSObject, NSApplicationDelegate {
    var dismissShelf: (() -> Void)?
    var openInbox: (() -> Void)?
    var menuBar: MenuBarInboxController?
    weak var inboxWindow: NSWindow?
    let dockController = InboxDockController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 { SnipController.shared.prepareRecognition() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(suspendOCR), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(resumeOCR), name: NSWorkspace.screensDidWakeNotification, object: nil)
        WeChatJournalSchedule.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resumeJournal),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func suspendOCR() { SnipController.shared.suspendRecognitionPreparation() }
    @objc private func resumeOCR() { SnipController.shared.prepareRecognition() }

    private var checkedJournalAccess = false

    func applicationDidBecomeActive(_ notification: Notification) {
        WeChatJournalSchedule.shared.prepareMorningAlerts()
        guard !checkedJournalAccess, WeChatJournalSchedule.shared.enabled,
              let grant = JournalModelAccess.active() else { return }
        checkedJournalAccess = true
        Task { @MainActor in
            guard NSApp.isActive, WeChatJournalSchedule.shared.enabled,
                  JournalModelAccess.active() == grant else { return }
            let ready = await CaptureModelService.prepareForAutomation(grant.config)
            let log = Logger(subsystem: "com.neven.suishouinbox", category: "JournalAccess")
            if ready {
                log.notice("Scheduled model keychain access ready")
            } else {
                log.warning("Scheduled model keychain access needs attention")
            }
        }
    }

    @objc private func resumeJournal() {
        WeChatJournalSchedule.shared.resumeAfterWake()
    }

    func applicationDidResignActive(_ notification: Notification) {
        dismissShelf?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuBar?.close()
        dismissShelf?()
        if restoreMinimizedInbox() { return false }
        // AppKit can count the shelf as visible before we dismiss it.
        guard hasVisibleWindows,
              !sender.windows.contains(where: { $0.isVisible && !($0 is NSPanel) }),
              let openInbox else { return true }
        openInbox()
        return false
    }

    func restoreMinimizedInbox() -> Bool {
        guard let inboxWindow, inboxWindow.isMiniaturized else { return false }
        inboxWindow.deminiaturize(nil)
        inboxWindow.makeKeyAndOrderFront(nil)
        return true
    }
}

private struct InboxWindowActions: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let handler: InboxReopenHandler
    let folderSync: CaptureFolderSync
    let store: CaptureStore
    let quickCapture: QuickCaptureController
    let clipboardShelf: ClipboardShelfController
    let selectWeek: () -> Void
    let navigate: (InboxNavigationRequest.Target) -> Void

    func body(content: Content) -> some View {
        content.background {
            InboxWindowControls(handler: handler).frame(width: 0, height: 0)
        }
        .onAppear {
            let showInbox = { [openWindow, weak clipboardShelf = clipboardShelf, weak handler = handler] in
                clipboardShelf?.dismissForInbox()
                if handler?.restoreMinimizedInbox() != true {
                    openWindow(id: "inbox")
                }
                NSApp.activate(ignoringOtherApps: true)
            }
            handler.openInbox = showInbox
            clipboardShelf.openInboxRecord = { id in
                navigate(.record(id))
                showInbox()
            }
            guard handler.menuBar == nil else { return }
            handler.menuBar = MenuBarInboxController(
                store: store,
                quickCapture: quickCapture,
                clipboardShelf: clipboardShelf,
                sync: folderSync,
                showDiary: { navigate(.journal); showInbox() },
                showSearch: {
                    navigate(.all)
                    showInbox()
                },
                showTask: { id in
                    navigate(.task(id))
                    showInbox()
                },
                showWeek: {
                    selectWeek()
                    showInbox()
                },
                showSettings: { [openSettings] in
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
            )
        }
    }
}

private struct InboxWindowControls: NSViewRepresentable {
    let handler: InboxReopenHandler

    func makeNSView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.installControls()
    }

    final class AttachmentView: NSView {
        weak var handler: InboxReopenHandler?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installControls()
        }

        func installControls() {
            guard let window, let closeButton = window.standardWindowButton(.closeButton) else { return }
            if handler?.inboxWindow !== window {
                handler?.inboxWindow = window
                handler?.dockController.attach(to: window)
            }
            closeButton.target = window
            closeButton.action = #selector(NSWindow.miniaturize(_:))
            closeButton.toolTip = "最小化"
        }
    }
}

extension CaptureKind {
    var tint: Color {
        switch self {
        case .task: SuishouTheme.task
        case .quote: SuishouTheme.quote
        case .thought: SuishouTheme.thought
        case .article: SuishouTheme.article
        case .inbox: SuishouTheme.muted
        }
    }
}
