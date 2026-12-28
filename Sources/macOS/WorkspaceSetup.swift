import Foundation

/// Each preference has one home. A deep link only changes the selected page.
enum WorkspaceSetup {
    static let selectionKey = "neven.settings.lastPage"

    enum Group: String, CaseIterable, Identifiable {
        case capture = "收集与整理"
        case devices = "设备与连接"
        case preferences = "偏好"

        var id: Self { self }
        var pages: [Page] {
            switch self {
            case .capture: [.capture, .ai, .schedule]
            case .devices: [.sync, .tasks]
            case .preferences: [.general]
            }
        }
    }

    enum Page: String, CaseIterable, Identifiable, Hashable {
        case capture, ai, schedule, sync, tasks, general

        var id: Self { self }

        var title: String {
            switch self {
            case .capture: "快速收集"
            case .ai: "智能助手"
            case .schedule: "自动日记"
            case .sync: "iCloud 同步"
            case .tasks: "外部应用"
            case .general: "通用"
            }
        }

        var purpose: String {
            switch self {
            case .capture: "在其他应用里随手记录想法、网页和截图。"
            case .schedule: "每天回顾昨天的记录。按需加入微信和飞书。"
            case .tasks: "把笔记、任务和收藏放进其他应用，编辑后再发送。"
            case .ai, .sync, .general: ""
            }
        }
    }

    /// Older installations could leave the retired Explore page selected.
    static func selection(_ value: String?) -> Page {
        value.flatMap(Page.init(rawValue:)) ?? .capture
    }

    static func openJournal(in defaults: UserDefaults = .standard) {
        defaults.set(Page.schedule.rawValue, forKey: selectionKey)
    }
}
