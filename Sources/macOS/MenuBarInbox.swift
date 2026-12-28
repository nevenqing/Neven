import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarInboxController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let recording: RecordingMenuItem
    private let clipboardShelf: ClipboardShelfController
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private var restoreFocus: Task<Void, Never>?

    init(
        store: CaptureStore, quickCapture: QuickCaptureController, clipboardShelf: ClipboardShelfController,
        sync: CaptureFolderSync, showDiary: @escaping () -> Void,
        showSearch: @escaping () -> Void, showTask: @escaping (UUID) -> Void, showWeek: @escaping () -> Void, showSettings: @escaping () -> Void
    ) {
        self.recording = RecordingMenuItem(sync: sync, showDiary: showDiary)
        self.clipboardShelf = clipboardShelf
        super.init()
        let capture = QuickCaptureController(store: store, menuBar: true)
        capture.categoryOverride = .task
        popover.contentViewController = NSHostingController(rootView: MenuBarInboxView(
            store: store, capture: capture, clipboardShelf: clipboardShelf,
            close: { [weak self] in self?.close() },
            showSearch: { [weak self] in self?.perform(showSearch) },
            showTask: { [weak self] id in self?.perform { showTask(id) } },
            showWeek: { [weak self] in self?.perform(showWeek) },
            showSettings: { [weak self] in self?.perform(showSettings) },
            showCapture: { [weak self] in
                guard let self else { return }
                close()
                quickCapture.show(returningTo: previousApp, window: previousWindow, responder: previousResponder)
            },
            showClipboard: { [weak self] in self?.showClipboard() }
        ))
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        if let button = statusItem.button {
            button.image = SuishouMacApp.menuBarMark
            button.toolTip = "括号清单"
            button.setAccessibilityLabel("括号清单")
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            close()
        } else {
            restoreFocus?.cancel()
            clipboardShelf.dismissForInbox()
            previousApp = NSWorkspace.shared.frontmostApplication
            previousWindow = NSApp.keyWindow
            previousResponder = previousWindow?.firstResponder
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    func close() {
        if popover.isShown { popover.close() }
    }

    private func perform(_ action: () -> Void) {
        close()
        action()
    }

    private func showClipboard() {
        close()
        guard let previousApp, !previousApp.isTerminated else {
            clipboardShelf.show()
            return
        }
        if previousApp.processIdentifier == NSRunningApplication.current.processIdentifier {
            clipboardShelf.show(for: previousApp, window: previousWindow, responder: previousResponder)
            return
        }

        restoreFocus?.cancel()
        if NSApp.isActive { previousApp.activate() }
        // Present the shelf after the original app regains focus and our activation has ended.
        restoreFocus = Task { [weak self] in
            for _ in 0..<20 {
                guard !Task.isCancelled else { return }
                if !NSApp.isActive,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp.processIdentifier {
                    self?.clipboardShelf.show(for: previousApp, window: nil, responder: nil)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            self?.clipboardShelf.show()
        }
    }
}

private struct MenuBarInboxView: View {
    @ObservedObject var store: CaptureStore
    @ObservedObject var capture: QuickCaptureController
    @ObservedObject var clipboardShelf: ClipboardShelfController
    let close: () -> Void
    let showSearch: () -> Void
    let showTask: (UUID) -> Void
    let showWeek: () -> Void
    let showSettings: () -> Void
    let showCapture: () -> Void
    let showClipboard: () -> Void
    @State private var deletionError: String?
    @StateObject private var completionMotion = TaskCompletionMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let background = Color(red: 0.11, green: 0.11, blue: 0.114)
    private let surface = Color.white.opacity(0.075)
    private let separator = Color.white.opacity(0.09)
    private let accent = Color(red: 0.58, green: 0.68, blue: 1)

    private var completionNotice: TaskCompletionUndo? {
        guard let notice = store.undoCompletion, notice.offeredAt == store.latestUndoDate else { return nil }
        return notice
    }

    var body: some View {
        let tasks = completionMotion.placement.forGrouping(store.records).filter {
            $0.kind == .task && !$0.completed && $0.archivedTaskStatus == nil
        }
        VStack(spacing: 0) {
            header(count: tasks.count)
            editor
                .padding(.horizontal, 16)
            if let error = deletionError ?? capture.error ?? store.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            taskList(tasks)
            if let notice = completionNotice, let task = store.records.first(where: { $0.id == notice.taskID }) {
                // Keep the last checkbox reachable throughout the in-place grace period.
                TaskCompletionToast(title: task.taskDisplayTitle) {
                    completionMotion.undo(notice, store: store, reduceMotion: reduceMotion)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            Rectangle().fill(separator).frame(height: 1)
            HStack(spacing: 8) {
                footerButton("全局搜索", icon: .search, action: showSearch)
                footerButton("本周日历", icon: .calendar, action: showWeek)
                footerButton("剪贴板", icon: .clipboard, action: showClipboard)
                    .help(clipboardShelf.shortcutAvailable ? "剪贴板历史  \(clipboardShelf.shortcutLabel)" : "剪贴板历史")
            }
            .padding(8)
        }
        .overlay(alignment: .bottom) {
            if completionNotice == nil, let notice = store.undoDeletion {
                DeletedRecordNotice(notice: notice) { store.restoreDeleted(notice.ids) } dismiss: {
                    store.dismissUndoNotice(notice)
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.bottom, 42)
            }
        }
        .background(InboxDeletionShortcut(undo: undoLastAction).frame(width: 0, height: 0))
        .frame(width: 330)
        .background(background)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 8) {
            BrandMark()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(SuishouBrand.name).font(.system(size: 18, weight: .semibold))
                Text("\(count) 项待办").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button(NativeShortcutAction.quick.title, action: showCapture)
                Button(SnipController.shared.menuTitle) {
                    close()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        SnipController.shared.begin()
                    }
                }
                Button("设置…", action: showSettings)
                Divider()
                Button("退出 括号清单") { NSApp.terminate(nil) }
            } label: {
                NevenActionIcon.more.image().frame(width: 30, height: 30)
            }
            .workspaceIconMenu()
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var editor: some View {
        HStack(spacing: 2) {
            CaptureTextEditor(
                text: $capture.draft,
                highlight: capture.visibleDeadline.map { NSRange($0.range, in: capture.draft) },
                save: addTask,
                cancel: close,
                dismissDeadline: capture.dismissDeadline(at:),
                placeholder: "添加任务…",
                fontSize: 13,
                verticalInset: 8
            )
            .frame(height: 38)
            Button(action: addTask) {
                NevenActionIcon.add.image()
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加任务")
            .disabled(capture.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(.trailing, 5)
        }
        .background(surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(separator).allowsHitTesting(false) }
    }

    private func taskList(_ tasks: [Capture]) -> some View {
        ScrollView {
            if tasks.isEmpty {
                NevenModule.task.label("暂无待办任务", size: 16)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 76)
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(tasks) { grouped in
                        let task = completionMotion.placement.displayed(grouped)
                        HStack(spacing: 8) {
                            Button {
                                completionMotion.toggle(task.id, store: store, reduceMotion: reduceMotion)
                            } label: {
                                WorkspaceTaskMark(completed: task.completed)
                                    .frame(width: 28, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel((task.completed ? "标为未完成：" : "完成任务：") + task.taskDisplayTitle)
                            Button {
                                showTask(task.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Text(task.taskDisplayTitle).font(.system(size: 13)).lineLimit(1)
                                        .strikethrough(task.completed)
                                        .foregroundStyle(task.completed ? Color.secondary : Color.white)
                                    Spacer(minLength: 4)
                                    if let label = task.deadlineLabel {
                                        Text(label)
                                            .font(.system(size: 11).monospacedDigit())
                                            .fixedSize(horizontal: true, vertical: false)
                                            .foregroundStyle(task.deadlineColor())
                                    }
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("打开任务 " + task.taskDisplayTitle)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 34)
                        .background(surface.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                        .recordContextMenu(id: task.id, onDelete: { id in
                            if store.delete(id) {
                                deletionError = nil
                            } else {
                                deletionError = "删除失败。\(store.errorMessage ?? "请再试一次。")"
                                store.clearError()
                            }
                        })
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .frame(height: tasks.isEmpty ? 76 : CGFloat(min(tasks.count, 8) * 36 + 14))
        .accessibilityLabel("未完成任务")
    }

    private func undoLastAction() -> Bool {
        guard let notice = completionNotice else { return store.undoLastDeletion() }
        completionMotion.undo(notice, store: store, reduceMotion: reduceMotion)
        return true
    }

    private func addTask() {
        capture.saveDraft()
    }

    private func footerButton(_ title: String, icon: NevenActionIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.label(title)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(accent)
    }
}

// The Mac is a reader only. No remote microphone controls and no polling
// beyond the folder sync already used for diary additions.
@MainActor
private final class RecordingMenuItem: NSObject {
    private let sync: CaptureFolderSync
    private let showDiary: () -> Void
    private var status: NSStatusItem?
    private let panel = NSPopover()
    private var observer: AnyCancellable?
    private var expiry: Task<Void, Never>?

    init(sync: CaptureFolderSync, showDiary: @escaping () -> Void) {
        self.sync = sync
        self.showDiary = showDiary
        super.init()
        panel.behavior = .transient
        observer = sync.$recordingPresence.removeDuplicates().sink { [weak self] report in
            self?.update(report)
        }
    }

    private func update(_ report: DayRecordingPresence?) {
        expiry?.cancel()
        guard let report, report.visible(at: Date()) else {
            panel.close()
            if let status { NSStatusBar.system.removeStatusItem(status) }
            status = nil
            return
        }
        if status == nil { status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        if let button = status?.button {
            button.image = report.icon(at: .now).template(18)
            button.contentTintColor = report.stale(at: .now) ? .secondaryLabelColor :
                (report.phase == .paused ? .systemOrange : .systemRed)
            button.toolTip = report.label(at: .now) + " · Apple Watch"
            button.setAccessibilityLabel(button.toolTip)
            button.target = self
            button.action = #selector(toggle(_:))
        }
        let expiryDate = report.updated.addingTimeInterval(report.stale(at: Date()) ? 86400 : 151)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, expiryDate.timeIntervalSinceNow))) } catch { return }
            self?.update(report)
        }
    }

    @objc private func toggle(_ sender: NSStatusBarButton) {
        if panel.isShown { panel.close(); return }
        panel.contentViewController = NSHostingController(rootView: MacRecordingSummary(sync: sync) { [weak self] in
            self?.panel.close()
            self?.showDiary()
        })
        panel.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }
}

private extension DayRecordingPresence {
    func label(at date: Date) -> String {
        if stale(at: date) { return "等待同步" }
        switch phase {
        case .paused: return "已暂停"
        case .marked: return "正在记一条"
        case .recording: return "全天录音中"
        case .ended: return "记录已结束"
        }
    }
    func icon(at date: Date) -> NevenActionIcon {
        if stale(at: date) { return .warning }
        return phase == .paused ? .pause : phase == .marked ? .microphone : .waveform
    }
    func tint(at date: Date) -> Color {
        stale(at: date) ? .secondary : phase == .paused ? .orange : .red
    }
}

struct MacRecordingRail: View {
    @ObservedObject var sync: CaptureFolderSync
    let showDiary: () -> Void
    @State private var showing = false

    var body: some View {
        if let report = sync.recordingPresence, report.phase != .ended {
            TimelineView(.periodic(from: .now, by: 10)) { tick in
                if report.visible(at: tick.date) {
                    Button { showing.toggle() } label: {
                        report.icon(at: tick.date).image(19)
                            .foregroundStyle(report.tint(at: tick.date))
                            .frame(width: 34, height: 30)
                            .background(report.tint(at: tick.date).opacity(0.09), in: Capsule())
                            .frame(width: 40, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(report.label(at: tick.date))
                    .accessibilityLabel(report.label(at: tick.date))
                    .popover(isPresented: $showing, arrowEdge: .trailing) {
                        MacRecordingSummary(sync: sync) { showing = false; showDiary() }
                    }
                }
            }
        }
    }
}

private struct MacRecordingSummary: View {
    @ObservedObject var sync: CaptureFolderSync
    let showDiary: () -> Void
    @State private var excerpt: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let report = sync.recordingPresence {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    HStack(spacing: 9) {
                        report.icon(at: tick.date).image(18).foregroundStyle(report.tint(at: tick.date))
                        Text(report.label(at: tick.date)).font(.headline)
                        Spacer()
                        let seconds = report.seconds(at: tick.date)
                        Text(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    Text("Apple Watch · 状态更新于")
                    Text(report.updated, style: .time)
                }.font(.caption).foregroundStyle(.secondary)
                if let excerpt {
                    Divider()
                    Text("最近的日记摘录").font(.caption).foregroundStyle(.secondary)
                    Text(excerpt).lineLimit(3).privacySensitive()
                }
            }
            Button(action: showDiary) {
                HStack { Text("查看日记"); Spacer(); NevenActionIcon.forward.image(14) }
                    .foregroundStyle(Color.accentColor).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .task(id: sync.recordingPresence?.updated) {
            // Read only text already accepted by the user's journal.
            excerpt = nil
            guard let report = sync.recordingPresence else { return }
            let day = DiaryBrowser.key(report.updated)
            let start = DiaryBrowser.calendar.dateComponents([.hour, .minute], from: report.start)
            let earliest = day == DiaryBrowser.key(report.start) ? String(format: "%02d:%02d", start.hour ?? 0, start.minute ?? 0) : ""
            excerpt = sync.insightCatalog.diary?[day]?.last(where: {
                $0.sources.contains(DiaryActivity.ambient.rawValue) && ($0.time ?? "") >= earliest
            })?.sentence
        }
        .padding(17).frame(width: 298)
    }
}
