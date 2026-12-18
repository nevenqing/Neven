import SwiftUI

struct WorkspaceSettingsSidebar: View {
    @Binding var setup: WorkspaceSetup

    var body: some View {
        List(selection: Binding<WorkspaceSetup.Page?>(get: { setup.page }, set: { if let target = $0 { setup.visit(target) } })) {
            item(.home)
            Section("设备") { item(.sync); item(.devices) }
            Section("服务") {
                item(.ai)
                if setup.personal { item(.sources) }
                item(.schedule)
                if setup.personal { item(.feishu) }
            }
            Section("本机") { item(.general); item(.shortcuts) }
        }
        .listStyle(.sidebar)
        .frame(width: 175)
    }

    private func item(_ page: WorkspaceSetup.Page) -> some View {
        HStack(spacing: 9) {
            WorkspaceSettingIcon(page: page, selected: setup.page == page)
            Text(page.rawValue).lineLimit(1)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .tag(page)
        .accessibilityIdentifier("setup-\(page.symbol)")
    }
}

/// Use the same 24-unit grid as SidebarIcon. The enclosing row supplies the ink,
/// including the native selection color when the settings window loses focus.
struct WorkspaceSettingIcon: View {
    let page: WorkspaceSetup.Page
    var selected = false

    var body: some View {
        Group {
            if page == .schedule {
                NevenModule.diary.image().interpolation(.high).resizable().scaledToFit()
            } else if page == .ai {
                Canvas { context, size in
                    let side = size.width * 22 / 24
                    context.translateBy(x: size.width / 24, y: size.height / 24)
                    context.fill(Path(AIEyeArt.brackets(side)), with: .foreground)
                    context.fill(Path(AIEyeArt.eyes(side)), with: .foreground)
                }
            } else {
                NevenActionIcon.named(page.symbol, size: 18)
            }
        }
        .frame(width: 18, height: 18)
        .opacity(selected ? 1 : 0.78)
        .accessibilityHidden(true)
    }
}
