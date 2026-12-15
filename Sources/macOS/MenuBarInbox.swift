import AppKit
import SwiftUI

@MainActor
final class MenuBarInboxController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let clipboardShelf: ClipboardShelfController
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private var restoreFocus: Task<Void, Never>?

    init(
        store: CaptureStore, quickCapture: QuickCaptureController, clipboardShelf: ClipboardShelfController,
        showInbox: @escaping () -> Void, showTask: @escaping (UUID) -> Void, showWeek: @escaping () -> Void, showSettings: @escaping () -> Void
    ) {
        self.clipboardShelf = clipboardShelf
        super.init()
        let capture = QuickCaptureController(store: store, menuBar: true)
        capture.categoryOverride = .task
        popover.contentViewController = NSHostingController(rootView: MenuBarInboxView(
            store: store, capture: capture, clipboardShelf: clipboardShelf,
            close: { [weak self] in self?.close() },
            showInbox: { [weak self] in self?.perform(showInbox) },
            showTask: { [weak self] id in self?.perform { showTask(id) } },
            showWeek: { [weak self] in self?.perform(showWeek) },
            showSettings: { [weak self] in self?.perform(showSettings) },
            showCapture: { [weak self] in
                guard let self else { return }
                close()
                quickCapture.show(category: .task, date: nil, returningTo: previousApp, window: previousWindow, responder: previousResponder)
            },
            showClipboard: { [weak self] in self?.showClipboard() },
            requestPasteAccess: { [weak self] in self?.perform(clipboardShelf.requestPasteAccess) }
        ))
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        if let button = statusItem.button {
            button.image = SuishouMacApp.menuBarMark
            button.toolTip = "Neven"
            button.setAccessibilityLabel("Neven")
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
    let showInbox: () -> Void
    let showTask: (UUID) -> Void
    let showWeek: () -> Void
    let showSettings: () -> Void
    let showCapture: () -> Void
    let showClipboard: () -> Void
    let requestPasteAccess: () -> Void
    @State private var deletionError: String?

    private let background = Color(red: 0.11, green: 0.11, blue: 0.114)
    private let surface = Color.white.opacity(0.075)
    private let separator = Color.white.opacity(0.09)
    private let accent = Color(red: 0.58, green: 0.68, blue: 1)

    private var tasks: [Capture] {
        store.records.filter { $0.kind == .task && !$0.completed && $0.archivedTaskStatus == nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            editor
                .padding(.horizontal, 16)
            if let error = deletionError ?? capture.error ?? store.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            taskList
            Rectangle().fill(separator).frame(height: 1)
            HStack(spacing: 8) {
                footerButton("收件箱", icon: "tray", action: showInbox)
                footerButton("本周日历", icon: "calendar", action: showWeek)
                footerButton("剪贴板", icon: "clipboard", action: showClipboard)
            }
            .padding(8)
        }
        .overlay(alignment: .bottom) {
            if let notice = store.undoDeletion {
                DeletedRecordNotice(notice: notice) { store.restoreDeleted(notice.ids) } dismiss: {
                    store.dismissUndoNotice(notice)
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.bottom, 42)
            }
        }
        .background(InboxDeletionShortcut(undo: store.undoLastDeletion).frame(width: 0, height: 0))
        .frame(width: 330)
        .background(background)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: SuishouBrand.mark)
                .resizable().scaledToFit()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SuishouBrand.name).font(.system(size: 18, weight: .semibold))
                Text("\(tasks.count) 项待办").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("新建记录", action: showCapture)
                Button(clipboardShelf.shortcutAvailable ? "剪贴板历史  \(clipboardShelf.shortcutLabel)" : "剪贴板历史",
                       action: showClipboard)
                Button("启用直接粘贴…", action: requestPasteAccess)
                Button("设置…", action: showSettings)
                Divider()
                Button("退出 Neven") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).frame(width: 30, height: 30)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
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
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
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

    private var taskList: some View {
        ScrollView {
            if tasks.isEmpty {
                NevenModule.task.label("暂无待办任务", size: 16)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 76)
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(tasks) { task in
                        HStack(spacing: 8) {
                            Button {
                                store.toggleCompleted(task.id)
                            } label: {
                                Image(systemName: "square")
                                    .font(.system(size: 14))
                                    .foregroundStyle(accent)
                                    .frame(width: 24, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("完成任务：\(task.taskDisplayTitle)")
                            Button {
                                showTask(task.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Text(task.taskDisplayTitle).font(.system(size: 13)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let label = task.deadlineLabel {
                                        Text(label)
                                            .font(.system(size: 11).monospacedDigit())
                                            .fixedSize(horizontal: true, vertical: false)
                                            .foregroundStyle(task.deadlineIsOverdue ? Color.orange : accent)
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

    private func addTask() {
        capture.saveDraft()
    }

    private func footerButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title).font(.system(size: 13, weight: .medium))
            } icon: {
                Image(systemName: icon).font(.system(size: 14))
            }
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(accent)
    }
}
