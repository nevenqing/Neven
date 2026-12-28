import Foundation

/// Every setting has one home. A shortcut may select a page, but never changes its configuration.
enum WorkspaceSetup {
    static let selectionKey = "neven.settings.lastPage"

    enum Page: String, CaseIterable, Identifiable, Hashable {
        case general, explore, capture, sync, ai, tasks, schedule

        var id: Self { self }

        var title: String {
            switch self {
            case .general: "通用"
            case .explore: "探索括号清单"
            case .capture: "快速收集"
            case .sync: "同步与设备"
            case .ai: "AI 服务"
            case .tasks: "任务与连接"
            case .schedule: "自动日记"
            }
        }
    }

    static func openExplore(in defaults: UserDefaults = .standard) {
        defaults.set(Page.explore.rawValue, forKey: selectionKey)
    }

    static func openJournal(in defaults: UserDefaults = .standard) {
        defaults.set(Page.schedule.rawValue, forKey: selectionKey)
    }
}
