import Foundation

/// The public and personal editions use the same destinations except for
/// local third-party authorizations, which only exist in the personal edition.
enum WorkspaceSetup {
    static let selectionKey = "neven.settings.lastPage"

    enum Group: String, CaseIterable, Identifiable {
        case capture = "主动收集"
        case automatic = "自动收集"
        case intelligence = "智能服务"
        case preferences = "数据与偏好"

        var id: Self { self }
        var pages: [Page] {
            switch self {
            case .capture: [.capture, .phone, .watch]
            case .automatic: [.sources, .schedule]
            case .intelligence: [.ai]
            #if BRACKET_PUBLIC_CN || NEVEN_STANDALONE
            case .preferences: [.sync, .privacy, .general]
            #else
            case .preferences: [.sync, .permissions, .privacy, .general]
            #endif
            }
        }
    }

    enum Page: String, CaseIterable, Identifiable, Hashable {
        case capture, phone, watch, sources, schedule, ai, sync, permissions, privacy, general

        var id: Self { self }

        var title: String {
            switch self {
            case .capture: "Mac"
            case .phone: "iPhone"
            case .watch: "Apple Watch"
            case .sources: "连接器"
            case .schedule: "自动日记"
            case .ai: "模型与用途"
            case .sync: "iCloud 同步"
            case .permissions: "应用访问"
            case .privacy: "隐私与数据"
            case .general: "通用"
            }
        }

        var purpose: String {
            switch self {
            case .phone: "在 iPhone 上点侧栏头像 → 设置 → iPhone。"
            case .watch: "在配对的 iPhone 上点侧栏头像 → 设置 → Apple Watch。"
            case .schedule: "每天在这台 Mac 上整理前一天的记录。"
            case .permissions: "按应用管理哪些记录和背景资料可以被访问。"
            case .capture, .sources, .ai, .sync, .privacy, .general: ""
            }
        }
    }

    /// Unsupported pages, including the former task handoff, fall back to Mac.
    static func selection(_ value: String?) -> Page {
        guard let value, let page = Page(rawValue: value),
              Group.allCases.contains(where: { $0.pages.contains(page) }) else { return .capture }
        return page
    }

    static func open(_ page: Page, in defaults: UserDefaults = .standard) {
        defaults.set(page.rawValue, forKey: selectionKey)
    }

    static func openJournal(in defaults: UserDefaults = .standard) {
        open(.schedule, in: defaults)
    }
}
