import AppKit
import Combine
import SwiftUI

struct InboxNavigationRequest: Equatable {
    enum Target: Equatable { case all, task(UUID), record(UUID) }
    var id = UUID()
    let target: Target
}

@main
struct SuishouMacApp: App {
    @NSApplicationDelegateAdaptor private var reopenHandler: InboxReopenHandler
    @StateObject private var store: CaptureStore
    @StateObject private var folderSync: CaptureFolderSync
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
        let store = CaptureStore()
        let history = store.localDirectory.appendingPathComponent("Clipboard/history.json")
        let shelf = ClipboardShelfController(store: ClipboardStore(storageURL: history), inbox: store)
        let classifications = InboxClassificationStore(directory: store.localDirectory)
        if !WorkspaceConfiguration.current.localJournalSourcesEnabled {
            JournalDocumentStore.shared.localRecords = { [weak store] in store?.readableRecords }
            JournalDocumentStore.shared.localSection = { [weak classifications] record in
                guard let classifications, let topic = classifications.topicID(for: record) else { return nil }
                let title = classifications.title(in: record.category, selection: topic)
                return JournalSection.allCases.first { title.hasSuffix($0.rawValue) }
            }
        }
        classifications.separateImportedTaskHistory(records: store.records)
        store.recurringTaskTopic = { [weak classifications] task in classifications?.topicID(for: task) }
        let capture = QuickCaptureController(store: store, classifications: classifications)
        let detail = InboxDetailSession()
        _detailSession = StateObject(wrappedValue: detail)
        _audioTranscription = StateObject(wrappedValue: AutomaticAudioTranscription(store: store, detailSession: detail))
        _classifications = StateObject(wrappedValue: classifications)
        capture.beforeShowing = { [weak shelf] in shelf?.dismissForInbox() }
        _store = StateObject(wrappedValue: store)
        let diarySync = CaptureFolderSync(store: store, localBrowseCatalog: {
            var catalog = classifications.browseCatalog
            let journal = JournalDocumentStore.shared
            let receipts = Set(journal.days.flatMap { day, page in
                journal.unsavedDays.contains(day) ? [] : Array(page.acceptedMobileEntries ?? [])
            })
            if !receipts.isEmpty { catalog.diaryReceipts = receipts }
            let statuses = journal.days.compactMapValues(\.visibleStatus)
            if !statuses.isEmpty { catalog.diaryStatus = statuses }
            catalog.diary = journal.days.mapValues { day in
                func lines(_ items: [JournalItem], supplemental: Bool) -> [CaptureBrowseCatalog.DiaryLine] {
                    JournalItem.chronological(items).compactMap { item in
                        guard !item.sentence.isEmpty else { return nil }
                        return .init(id: item.id, time: item.timeLabel, section: item.section.rawValue,
                                     sentence: item.sentence, sources: Set(item.evidence.map { $0.source.rawValue }).sorted(),
                                     supplemental: supplemental, sourceMethods: supplemental ? nil : FlowStatistics.journalMethods(item.evidence))
                    }
                }
                return lines(day.items, supplemental: false) + lines(day.pending, supplemental: true)
            }
            return catalog
        }, applyOrder: classifications.applySidebarOrders, applyMobileTopics: classifications.applyMobileTopics)
        diarySync.acceptSidebar = classifications.acceptSidebar
        diarySync.acceptDiary = { addition in
            JournalDocumentStore.shared.acceptMobileEntry(addition.id, day: addition.day, section: addition.section,
                                                          minute: addition.minute, text: addition.sentence)
        }
        _folderSync = StateObject(wrappedValue: diarySync)
        // Keep publishing generated days even when the user has closed the main window.
        journalChanges = JournalDocumentStore.shared.$days.dropFirst().sink { [weak diarySync] _ in
            diarySync?.schedule()
        }
        _selectionCapture = StateObject(wrappedValue: SelectionCapture(store: store))
        _quickCapture = StateObject(wrappedValue: capture)
        _feishuInbox = StateObject(wrappedValue: FeishuInbox(store: store))
        _clipboardShelf = StateObject(wrappedValue: shelf)
    }

    var body: some Scene {
        Window("Neven", id: "inbox") {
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
                folderSync: folderSync
            )
                .frame(minWidth: 490, minHeight: 460)
                .modifier(InboxWindowActions(
                    handler: reopenHandler,
                    store: store,
                    quickCapture: quickCapture,
                    clipboardShelf: clipboardShelf,
                    selectWeek: { weekRequest = UUID() },
                    navigate: { inboxRequest = InboxNavigationRequest(target: $0) }
                ))
                .onAppear {
                    reopenHandler.dismissShelf = { [weak shelf = clipboardShelf] in shelf?.dismissForInbox() }
                    setAppearance(followsSystemAppearance)
                    quickCapture.registerShortcut(NativeShortcutAction.quick.saved)
                    clipboardShelf.start(shortcut: NativeShortcutAction.clipboard.saved)
                    selectionCapture.start()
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
                .task { await folderSync.runWhileOpen() }
                .onReceive(classifications.objectWillChange) { _ in folderSync.schedule() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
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

        }

        Settings {
            TabView {
                Form {
                    Toggle("跟随系统外观", isOn: $followsSystemAppearance)
                        .onChange(of: followsSystemAppearance) { _, follow in setAppearance(follow) }
                    ClipboardHistorySettings(store: clipboardShelf.clipboardStore)
                }
                .formStyle(.grouped)
                .tabItem { Label("通用", systemImage: "gearshape") }
                CaptureSyncSettings(sync: folderSync)
                    .tabItem { Label("同步", systemImage: "icloud") }
                if WorkspaceConfiguration.current.allowsPersonalConnections {
                    WorkspaceConnectionSettings()
                        .tabItem { Label("AI 与连接", systemImage: "sparkles") }
                    FeishuSettingsView(inbox: feishuInbox)
                        .tabItem { Label("飞书", systemImage: "bubble.left.and.bubble.right") }
                }
                if WorkspaceConfiguration.current.localJournalSourcesEnabled {
                    JournalConnectionSettings()
                        .tabItem { NevenModule.diary.label("日记", size: 16) }
                }
                NativeShortcutSettingsView(quick: quickCapture, clipboard: clipboardShelf, selection: selectionCapture)
                    .tabItem { Label("快捷键", systemImage: "keyboard") }
            }
            .frame(width: 510, height: 330)
        }
    }

    private func setAppearance(_ followsSystem: Bool) {
        NSApp.appearance = followsSystem ? nil : NSAppearance(named: .aqua)
    }

    static let menuBarMark: NSImage = {
        let image = SuishouBrand.asset("MenuMark") ?? NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "Neven") ?? NSImage()
        image.size = NSSize(width: 18, height: 16)
        image.isTemplate = true
        return image
    }()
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
            Button("新建记录") {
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        WeChatJournalSchedule.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resumeJournal),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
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
                showInbox: {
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
            handler?.inboxWindow = window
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
