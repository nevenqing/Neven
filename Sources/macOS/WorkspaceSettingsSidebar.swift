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
            } else {
                Canvas { context, size in
                    context.scaleBy(x: size.width / 24, y: size.height / 24)
                    draw(in: &context)
                }
            }
        }
        .frame(width: 18, height: 18)
        .opacity(selected ? 1 : 0.78)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext) {
        let stroke = StrokeStyle(lineWidth: 1.95, lineCap: .round, lineJoin: .round)
        var path = Path()
        func line(_ points: CGPoint...) { path.addLines(points) }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            path.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: height),
                                cornerSize: CGSize(width: radius, height: radius))
        }
        switch page {
        case .home:
            line(.init(x: 2, y: 10.5), .init(x: 12, y: 2.5), .init(x: 22, y: 10.5))
            path.move(to: .init(x: 4.5, y: 8.5))
            path.addLine(to: .init(x: 4.5, y: 18.5))
            path.addQuadCurve(to: .init(x: 7, y: 21), control: .init(x: 4.5, y: 21))
            path.addLine(to: .init(x: 17, y: 21))
            path.addQuadCurve(to: .init(x: 19.5, y: 18.5), control: .init(x: 19.5, y: 21))
            path.addLine(to: .init(x: 19.5, y: 8.5))
            line(.init(x: 12, y: 21), .init(x: 12, y: 14.5))
        case .sync:
            path.move(to: .init(x: 6.5, y: 19))
            path.addCurve(to: .init(x: 6.2, y: 10), control1: .init(x: 0.5, y: 19), control2: .init(x: 0.3, y: 10.5))
            path.addCurve(to: .init(x: 18.5, y: 11), control1: .init(x: 7.5, y: 2.3), control2: .init(x: 18.3, y: 3.3))
            path.addCurve(to: .init(x: 18, y: 19), control1: .init(x: 23.6, y: 11.7), control2: .init(x: 23.3, y: 19))
            path.closeSubpath()
        case .devices:
            box(5, 5, 13.5, 14, 4)
            line(.init(x: 8, y: 2), .init(x: 15.5, y: 2))
            line(.init(x: 8, y: 22), .init(x: 15.5, y: 22))
            line(.init(x: 20.5, y: 9), .init(x: 20.5, y: 11))
        case .ai:
            context.translateBy(x: 1, y: 1)
            context.fill(Path(AIEyeArt.brackets(22)), with: .foreground)
            context.fill(Path(AIEyeArt.eyes(22)), with: .foreground)
            return
        case .sources:
            line(.init(x: 12, y: 2), .init(x: 12, y: 11))
            line(.init(x: 8.5, y: 7.5), .init(x: 12, y: 11), .init(x: 15.5, y: 7.5))
            line(.init(x: 6, y: 7), .init(x: 2.5, y: 13.5), .init(x: 2.5, y: 18))
            path.addQuadCurve(to: .init(x: 5.5, y: 21), control: .init(x: 2.5, y: 21))
            path.addLine(to: .init(x: 18.5, y: 21))
            path.addQuadCurve(to: .init(x: 21.5, y: 18), control: .init(x: 21.5, y: 21))
            path.addLine(to: .init(x: 21.5, y: 13.5))
            path.addLine(to: .init(x: 18, y: 7))
            line(.init(x: 2.5, y: 13.5), .init(x: 8, y: 13.5), .init(x: 10, y: 16),
                 .init(x: 14, y: 16), .init(x: 16, y: 13.5), .init(x: 21.5, y: 13.5))
        case .schedule:
            return
        case .feishu:
            path.move(to: .init(x: 16.5, y: 6))
            path.addQuadCurve(to: .init(x: 13, y: 3), control: .init(x: 16.5, y: 3))
            path.addLine(to: .init(x: 6, y: 3))
            path.addQuadCurve(to: .init(x: 2.5, y: 6.5), control: .init(x: 2.5, y: 3))
            path.addLine(to: .init(x: 2.5, y: 15))
            path.addLine(to: .init(x: 6, y: 12.5))
            path.move(to: .init(x: 15, y: 18.5))
            path.addLine(to: .init(x: 11.5, y: 18.5))
            path.addQuadCurve(to: .init(x: 8.5, y: 15.5), control: .init(x: 8.5, y: 18.5))
            path.addLine(to: .init(x: 8.5, y: 12))
            path.addQuadCurve(to: .init(x: 11.5, y: 9), control: .init(x: 8.5, y: 9))
            path.addLine(to: .init(x: 18.5, y: 9))
            path.addQuadCurve(to: .init(x: 21.5, y: 12), control: .init(x: 21.5, y: 9))
            path.addLine(to: .init(x: 21.5, y: 15.5))
            path.addQuadCurve(to: .init(x: 19, y: 18.5), control: .init(x: 21.5, y: 18.5))
            path.addLine(to: .init(x: 19, y: 21.5))
            path.closeSubpath()
        case .general:
            // Rounded teeth remain distinct at sidebar size.
            path.addEllipse(in: CGRect(x: 8.7, y: 8.7, width: 6.6, height: 6.6))
            for tooth in 0..<8 {
                for (offset, radius) in [(-0.5, 8.0), (-0.28, 8), (-0.17, 10), (0.17, 10), (0.28, 8)] {
                    let angle = (CGFloat(tooth) + offset) * .pi / 4
                    let pt = CGPoint(x: 12 + cos(angle) * radius, y: 12 + sin(angle) * radius)
                    if tooth == 0 && offset == -0.5 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
            }
            path.closeSubpath()
        case .shortcuts:
            box(2, 5, 20, 14, 3.5)
            for y: CGFloat in [9, 12] {
                for x: CGFloat in [6, 10, 14, 18] {
                    context.fill(Path(ellipseIn: CGRect(x: x - 0.95, y: y - 0.95, width: 1.9, height: 1.9)), with: .foreground)
                }
            }
            line(.init(x: 8, y: 15.5), .init(x: 16, y: 15.5))
        }
        context.stroke(path, with: .foreground, style: stroke)
    }
}
