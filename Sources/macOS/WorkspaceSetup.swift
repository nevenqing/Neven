import Foundation

/// Every setting has one home. A shortcut may select a page, but never changes its configuration.
enum WorkspaceSetup {
    static let selectionKey = "neven.settings.lastPage"

    enum Page: String, CaseIterable, Identifiable, Hashable {
        case general, capture, sync, ai, tasks, schedule

        var id: Self { self }

        var title: String {
            switch self {
            case .general: "通用"
            case .capture: "快速收集"
            case .sync: "同步与设备"
            case .ai: "AI 服务"
            case .tasks: "任务与连接"
            case .schedule: "自动日记"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .capture: "tray.and.arrow.down"
            case .sync: "icloud"
            case .ai: "sparkles"
            case .tasks: "checkmark.circle"
            case .schedule: "book.closed"
            }
        }
    }

    static func openJournal(in defaults: UserDefaults = .standard) {
        defaults.set(Page.schedule.rawValue, forKey: selectionKey)
    }
}
