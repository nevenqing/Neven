import SwiftUI

/// Module identity is independent of the system symbols for actions (finish, edit, etc.).
enum NevenModule: String, CaseIterable {
    case note = "NevenNote"
    case task = "NevenTask"
    case bookmark = "NevenBookmark"
    case diary = "NevenDiary"

    func asset(selected: Bool = false) -> String {
        rawValue + (selected ? "Selected" : "")
    }

    private var fallback: String {
        switch self {
        case .note: "note.text"
        case .task: "checkmark.circle"
        case .bookmark: "bookmark"
        case .diary: "book"
        }
    }

    #if os(macOS)
    @MainActor private static let images: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for module in allCases {
            for selected in [false, true] {
                let name = module.asset(selected: selected)
                if let image = SuishouBrand.asset(name) {
                    image.isTemplate = true
                    image.size = NSSize(width: 16, height: 16)
                    result[name] = image
                }
            }
        }
        return result
    }()

    @MainActor func menuImage(selected: Bool = false) -> NSImage {
        Self.images[asset(selected: selected)] ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil) ?? NSImage()
    }
    #endif

    @MainActor func image(selected: Bool = false) -> Image {
        #if os(macOS)
        Image(nsImage: menuImage(selected: selected)).renderingMode(.template)
        #else
        Image(asset(selected: selected)).renderingMode(.template)
        #endif
    }

    @MainActor func glyph(_ size: CGFloat, selected: Bool = false) -> some View {
        image(selected: selected).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    // A menu can flatten a modified icon and apply its accessibilityHidden
    // to the entire row. Supply a plain Image with the requested intrinsic size.
    @MainActor func label(_ title: String, size: CGFloat = 18) -> some View {
        Label { Text(title) } icon: { labelImage(size) }
    }

    @MainActor private func labelImage(_ side: CGFloat) -> Image {
        #if os(macOS)
        guard let icon = menuImage().copy() as? NSImage else { return Image(systemName: fallback) }
        icon.size = CGSize(width: side, height: side)
        return Image(nsImage: icon).renderingMode(.template)
        #else
        guard let cg = UIImage(named: asset())?.cgImage else { return Image(systemName: fallback) }
        let icon = UIImage(cgImage: cg, scale: CGFloat(cg.width) / side, orientation: .up)
        return Image(uiImage: icon.withRenderingMode(.alwaysTemplate))
        #endif
    }
}

extension CaptureCategory {
    var moduleGlyph: NevenModule {
        switch self {
        case .task: .task
        case .idea, .memo: .note
        case .collection: .bookmark
        }
    }
}

/// Match the module art's 24-point grid, round strokes and two-point safe edge.
enum SidebarIcon: Hashable {
    case module(NevenModule), today, yesterday, sunrise, week(forward: Bool), month, undated
    case completed, overdue, tray, folder, web, photo, file
    case symbol(String)

    static func media(_ symbol: String) -> SidebarIcon {
        switch symbol {
        case "globe": .web
        case "photo", "photo.on.rectangle": .photo
        case "doc", "doc.text": .file
        default: .symbol(symbol)
        }
    }

    @MainActor @ViewBuilder
    func glyph(_ side: CGFloat, selected: Bool) -> some View {
        switch self {
        case .module(let module):
            module.glyph(side, selected: selected)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: side * 0.85, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .symbolVariant(selected ? .fill : .none)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        case .today:
            TimelineView(.everyMinute) { tick in
                drawing(side, selected, day: Calendar.current.component(.day, from: tick.date))
            }
        default:
            drawing(side, selected)
        }
    }

    #if os(iOS)
    // Native pickers require a plain image. Reuse the sidebar drawing, refreshing
    // only the "today" entry when the calendar day changes.
    @MainActor private static var menuCache: [SidebarIcon: (day: Int, image: Image)] = [:]

    @MainActor func timeMenuImage() -> Image {
        let day = self == .today ? Calendar.current.component(.day, from: .now) : 0
        if let hit = Self.menuCache[self], hit.day == day { return hit.image }
        let renderer = ImageRenderer(content: drawing(19, false, day: day).foregroundStyle(.black))
        renderer.scale = 3
        guard let mask = renderer.uiImage else { return NevenActionIcon.calendar.image(19) }
        let icon = Image(uiImage: mask.withRenderingMode(.alwaysTemplate))
        Self.menuCache[self] = (day, icon)
        return icon
    }
    #endif

    private func drawing(_ side: CGFloat, _ selected: Bool, day: Int = 0) -> some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 24, y: size.height / 24)
            let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            func line(_ points: CGPoint...) {
                var path = Path()
                path.addLines(points)
                ctx.stroke(path, with: .foreground, style: stroke)
            }
            func box(_ y: CGFloat = 3, height: CGFloat = 18, radius: CGFloat = 4.5) -> Path {
                Path(roundedRect: CGRect(x: 3, y: y, width: 18, height: height), cornerRadius: radius)
            }
            func dot(_ x: CGFloat, _ y: CGFloat, radius: CGFloat = 1.1) {
                ctx.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)), with: .foreground)
            }
            // Punch details through the selected silhouette so the row color shows through.
            func outline(_ path: Path) {
                ctx.stroke(path, with: .foreground, style: stroke)
                if selected {
                    ctx.fill(path, with: .foreground)
                    ctx.blendMode = .destinationOut
                }
            }
            func number(_ value: Int, x: CGFloat = 12) {
                var text = ctx.resolve(Text(String(value)).font(.system(size: 10.6, weight: .bold, design: .rounded)))
                text.shading = .foreground
                ctx.draw(text, at: CGPoint(x: x, y: 14.4))
            }
            let circle = Path(ellipseIn: CGRect(x: 3, y: 3, width: 18, height: 18))
            switch self {
            case .module, .symbol: break
            case .today, .week, .month, .undated:
                outline(box())
                line(.init(x: 4, y: 7.5), .init(x: 20, y: 7.5))
                switch self {
                case .today: number(day)
                case .month: number(30)
                case .week(let forward):
                    number(7, x: forward ? 8 : 16)
                    let tip: CGFloat = forward ? 18.5 : 5.5
                    let step: CGFloat = forward ? -2.6 : 2.6
                    let arrow = Path { path in
                        path.move(to: .init(x: tip + 2.3 * step, y: 14.5))
                        path.addLine(to: .init(x: tip, y: 14.5))
                        path.move(to: .init(x: tip + step, y: 12))
                        path.addLine(to: .init(x: tip, y: 14.5))
                        path.addLine(to: .init(x: tip + step, y: 17))
                    }
                    ctx.stroke(arrow, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                default: line(.init(x: 9, y: 14.5), .init(x: 15, y: 14.5))
                }
            case .completed:
                outline(box())
                line(.init(x: 7.5, y: 12), .init(x: 10.7, y: 15.3), .init(x: 16.6, y: 8.8))
            case .yesterday:
                var history = Path()
                history.addArc(center: .init(x: 12, y: 12), radius: 8.8, startAngle: .degrees(148), endAngle: .degrees(-158), clockwise: true)
                ctx.stroke(history, with: .foreground, style: stroke)
                line(.init(x: 3, y: 4), .init(x: 3, y: 9), .init(x: 8, y: 9))
                if selected {
                    dot(12, 12, radius: 6.4)
                    ctx.blendMode = .destinationOut
                }
                line(.init(x: 12, y: 8.5), .init(x: 12, y: 12), .init(x: 14.8, y: 14))
            case .overdue:
                outline(circle)
                line(.init(x: 12, y: 7), .init(x: 12, y: 12), .init(x: 8.8, y: 14))
                // Leave the warning open at small sizes, where a solid badge obscures the hands.
                ctx.blendMode = .clear
                dot(19.5, 17.6, radius: 5.1)
                ctx.blendMode = .normal
                line(.init(x: 19.5, y: 14.1), .init(x: 19.5, y: 17.6))
                dot(19.5, 21, radius: 1.15)
            case .sunrise:
                var sun = Path()
                sun.addArc(center: .init(x: 12, y: 16), radius: 5.6, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                outline(sun)
                ctx.blendMode = .normal
                line(.init(x: 2.5, y: 16), .init(x: 21.5, y: 16))
                line(.init(x: 7.5, y: 20), .init(x: 16.5, y: 20))
                line(.init(x: 12, y: 4), .init(x: 12, y: 6.5))
                line(.init(x: 4, y: 7), .init(x: 5.6, y: 8.6))
                line(.init(x: 20, y: 7), .init(x: 18.4, y: 8.6))
            case .folder:
                outline(Path(NevenActionIcon.folderPath))
                line(.init(x: 4, y: 10), .init(x: 20, y: 10))
            case .tray:
                outline(Path { path in
                    path.move(to: .init(x: 3, y: 12))
                    path.addLine(to: .init(x: 6, y: 5.8))
                    path.addQuadCurve(to: .init(x: 8.5, y: 4.5), control: .init(x: 6.6, y: 4.5))
                    path.addLine(to: .init(x: 15.5, y: 4.5))
                    path.addQuadCurve(to: .init(x: 18, y: 5.8), control: .init(x: 17.4, y: 4.5))
                    path.addLine(to: .init(x: 21, y: 12))
                    path.addLine(to: .init(x: 21, y: 16))
                    path.addQuadCurve(to: .init(x: 17.5, y: 19.5), control: .init(x: 21, y: 19.5))
                    path.addLine(to: .init(x: 6.5, y: 19.5))
                    path.addQuadCurve(to: .init(x: 3, y: 16), control: .init(x: 3, y: 19.5))
                    path.closeSubpath()
                })
                line(.init(x: 4, y: 12), .init(x: 8, y: 12), .init(x: 10, y: 14.5), .init(x: 14, y: 14.5), .init(x: 16, y: 12), .init(x: 20, y: 12))
            case .web:
                outline(circle)
                ctx.stroke(Path(ellipseIn: CGRect(x: 8, y: 3.5, width: 8, height: 17)), with: .foreground, style: stroke)
                line(.init(x: 4, y: 12), .init(x: 20, y: 12))
            case .photo:
                outline(box(4, height: 16, radius: 3.5))
                dot(8, 9, radius: 1.6)
                line(.init(x: 4.5, y: 17.5), .init(x: 9, y: 13), .init(x: 11, y: 15), .init(x: 16, y: 10), .init(x: 20, y: 14))
            case .file:
                outline(Path(roundedRect: CGRect(x: 5, y: 3, width: 14, height: 18), cornerRadius: 3))
                line(.init(x: 9, y: 9), .init(x: 15, y: 9))
                line(.init(x: 9, y: 13.5), .init(x: 13, y: 13.5))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
