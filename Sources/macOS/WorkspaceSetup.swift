import Foundation

/// Only navigation lives here. Starting or skipping the guide never resets
/// a user preference, requests a permission, or runs a connector.
struct WorkspaceSetup {
    enum Page: String, Identifiable, Hashable {
        case home = "开始使用", sync = "iCloud 同步", devices = "iPhone 与手表"
        case ai = "AI 与任务", sources = "日记来源", schedule = "自动日记"
        case feishu = "飞书收藏", general = "通用与剪贴板", shortcuts = "快捷键"

        var id: Self { self }
        var symbol: String {
            switch self {
            case .home: "house"
            case .sync: "icloud"
            case .devices: "applewatch"
            case .ai: "sparkles"
            case .sources: "tray.and.arrow.down"
            case .schedule: "book.closed"
            case .feishu: "bubble.left.and.bubble.right"
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            }
        }
    }

    let personal: Bool
    var page = Page.home
    var guiding = false

    var steps: [Page] {
        [.sync, .devices, .ai] + (personal ? [.sources] : []) +
            [.schedule] + (personal ? [.feishu] : []) + [.general, .shortcuts]
    }

    var step: Int? { guiding ? steps.firstIndex(of: page).map { $0 + 1 } : nil }

    mutating func visit(_ target: Page) {
        guard steps.contains(target) || target == .home else { return }
        page = target
        if page == .home { guiding = false }
    }

    mutating func advance() {
        if let step {
            visit(step < steps.count ? steps[step] : .home)
        } else {
            guiding = true
            visit(steps[0])
        }
    }

    mutating func back() {
        guard let step else { return }
        visit(step > 1 ? steps[step - 2] : .home)
    }
}
