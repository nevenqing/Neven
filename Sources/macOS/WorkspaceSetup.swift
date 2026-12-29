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
            #if BRACKET_PUBLIC_CN
            case .devices: [.sync]
            #else
            case .devices: [.sync, .tasks]
            #endif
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
            #if BRACKET_PUBLIC_CN
            case .schedule: "用这台 Mac 上的记录回顾昨天。"
            #else
            case .schedule: "每天回顾昨天的记录。按需加入微信和飞书。"
            #endif
            case .tasks: "把笔记、任务和收藏放进其他应用，编辑后再发送。"
            case .capture, .ai, .sync, .general: ""
            }
        }
    }

    /// Older installations could leave the retired Explore page selected.
    static func selection(_ value: String?) -> Page {
        #if BRACKET_PUBLIC_CN
        let page = value.flatMap(Page.init(rawValue:)) ?? .capture
        return page == .tasks ? .capture : page
        #else
        value.flatMap(Page.init(rawValue:)) ?? .capture
        #endif
    }

    static func openJournal(in defaults: UserDefaults = .standard) {
        defaults.set(Page.schedule.rawValue, forKey: selectionKey)
    }
}
