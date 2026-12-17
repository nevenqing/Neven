import SwiftUI

/// A single set of template images for SwiftUI, native toolbar menus and AppKit.
/// Colors belong to the control. Geometry and optical padding belong to the glyph.
enum NevenActionIcon: String, CaseIterable {
    case format = "textformat", checklist, table = "tablecells", attachment = "paperclip"
    case more = "ellipsis", close = "xmark", search = "magnifyingglass", calendar
    case filter = "line.3.horizontal.decrease", menu = "line.3.horizontal", list = "list.bullet"
    case sidebar = "sidebar.left", folder, trash, add = "plus", clock, recurrence = "repeat"
    case back = "chevron.left", forward = "chevron.right", send = "arrow.up"
    case expand = "arrow.up.left.and.arrow.down.right", collapse = "arrow.down.right.and.arrow.up.left"
    case copy = "doc.on.doc", keyboard = "keyboard.chevron.compact.down", ai = "sparkles"

    #if os(macOS)
    typealias Template = NSImage
    static let side = 18
    static let menuSide = 16
    static let target: CGFloat = 28
    static let spacing: CGFloat = 4
    #else
    typealias Template = UIImage
    static let side = 22
    static let menuSide = 19
    static let target: CGFloat = 44
    static let spacing: CGFloat = 2
    #endif

    private struct Key: Hashable {
        let glyph: NevenActionIcon
        let points: Int
    }

    @MainActor private static var templates: [Key: Template] = [:]

    @MainActor func template(_ points: Int) -> Template {
        let key = Key(glyph: self, points: points)
        if let hit = Self.templates[key] { return hit }
        // Rasterize once per optical size. A real image also works in native menu labels,
        // which can discard a Canvas or localize the system textformat symbol.
        let scale = 4
        let pixels = points * scale
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        let unit = CGFloat(pixels) / 24
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: unit, y: -unit)
        draw(in: context)
        guard let mask = context.makeImage() else { return fallback }
        #if os(macOS)
        let image = NSImage(cgImage: mask, size: CGSize(width: points, height: points))
        image.isTemplate = true
        #else
        let image = UIImage(cgImage: mask, scale: CGFloat(scale), orientation: .up).withRenderingMode(.alwaysTemplate)
        #endif
        Self.templates[key] = image
        return image
    }

    @MainActor private var fallback: Template {
        #if os(macOS)
        NSImage(systemSymbolName: rawValue, accessibilityDescription: nil) ?? NSImage()
        #else
        UIImage(systemName: rawValue) ?? UIImage()
        #endif
    }

    @MainActor func image(_ points: Int = Self.side) -> Image {
        #if os(macOS)
        Image(nsImage: template(points)).renderingMode(.template)
        #else
        Image(uiImage: template(points)).renderingMode(.template)
        #endif
    }

    @MainActor func control(_ points: Int = Self.side, target: CGFloat = Self.target) -> some View {
        image(points).frame(width: target, height: target).contentShape(Rectangle())
    }

    @MainActor func label(_ title: String, size: Int = Self.menuSide) -> some View {
        Label { Text(title) } icon: { image(size) }
    }

    /// Dynamic symbols may also describe media types or system states.
    @MainActor static func named(_ name: String, size: Int = Self.side) -> Image {
        Self(rawValue: name)?.image(size) ?? Image(systemName: name)
    }

    static var folderPath: CGPath {
        let path = CGMutablePath()
        path.move(to: .init(x: 3, y: 16.5))
        path.addLine(to: .init(x: 3, y: 7))
        path.addQuadCurve(to: .init(x: 6, y: 4), control: .init(x: 3, y: 4))
        path.addLine(to: .init(x: 9, y: 4))
        path.addLine(to: .init(x: 11.6, y: 6.5))
        path.addLine(to: .init(x: 18, y: 6.5))
        path.addQuadCurve(to: .init(x: 21, y: 9.5), control: .init(x: 21, y: 6.5))
        path.addLine(to: .init(x: 21, y: 16.5))
        path.addQuadCurve(to: .init(x: 17.5, y: 20), control: .init(x: 21, y: 20))
        path.addLine(to: .init(x: 6.5, y: 20))
        path.addQuadCurve(to: .init(x: 3, y: 16.5), control: .init(x: 3, y: 20))
        path.closeSubpath()
        return path
    }

    private func draw(in c: CGContext) {
        c.setLineWidth(1.95)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setStrokeColor(gray: 0, alpha: 1)
        c.setFillColor(gray: 0, alpha: 1)
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: endX, y: endY))
            c.strokePath()
        }
        func corner(_ x: CGFloat, _ y: CGFloat, _ mx: CGFloat, _ my: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            c.addLines(between: [.init(x: x, y: y), .init(x: mx, y: my), .init(x: endX, y: endY)])
            c.strokePath()
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                             cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.strokePath()
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            c.fillEllipse(in: .init(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }
        switch self {
        case .format:
            corner(1.5, 18.5, 6.6, 5.5, 11.7, 18.5)
            line(3.3, 14.2, 9.9, 14.2)
            c.strokeEllipse(in: CGRect(x: 14.1, y: 9.8, width: 8.1, height: 8.7))
            line(22.2, 9.8, 22.2, 18.5)
        case .checklist:
            dot(5.6, 6.9, 4.1)
            c.setBlendMode(.clear)
            c.setLineWidth(1.55)
            corner(3.7, 6.9, 5.1, 8.3, 7.55, 5.5)
            c.setBlendMode(.normal)
            c.setLineWidth(1.9)
            c.strokeEllipse(in: CGRect(x: 2.5, y: 14, width: 6.2, height: 6.2))
            line(13, 6.9, 21.5, 6.9)
            line(13, 17.1, 21.5, 17.1)
        case .table:
            c.setLineWidth(1.8)
            box(2.4, 3.6, 19.2, 16.8, 3.3)
            line(2.8, 9.1, 21.2, 9.1)
            line(2.8, 14.7, 21.2, 14.7)
            line(12, 9.1, 12, 20)
        case .attachment:
            c.translateBy(x: 12, y: 12)
            c.rotate(by: .pi / 4)
            c.setLineWidth(1.85)
            c.move(to: .init(x: -5.9, y: -4.2))
            c.addArc(center: .init(x: 0, y: 4.1), radius: 5.9, startAngle: .pi, endAngle: 0, clockwise: true)
            c.addArc(center: .init(x: 1.95, y: -6), radius: 3.95, startAngle: 0, endAngle: -.pi, clockwise: true)
            c.addArc(center: .init(x: 0, y: 4.1), radius: 2, startAngle: .pi, endAngle: 0, clockwise: true)
            c.addLine(to: .init(x: 2, y: -4.5))
            c.strokePath()
        case .more:
            for x: CGFloat in [4.5, 12, 19.5] { dot(x, 12, 1.8) }
        case .close:
            line(5, 5, 19, 19)
            line(19, 5, 5, 19)
        case .filter:
            line(2.5, 5.5, 21.5, 5.5)
            line(6, 12, 18, 12)
            line(9.5, 18.5, 14.5, 18.5)
        case .calendar:
            box(3, 3, 18, 18, 4.5)
            line(3.5, 7.5, 20.5, 7.5)
            for x: CGFloat in [7.8, 12, 16.2] {
                dot(x, 12.1, 1.05)
                dot(x, 16.35, 1.05)
            }
        case .search:
            c.strokeEllipse(in: CGRect(x: 3, y: 3, width: 13.9, height: 13.9))
            line(15, 15, 21, 21)
        case .menu:
            for y: CGFloat in [5.5, 12, 18.5] { line(3, y, 21, y) }
        case .list:
            for y: CGFloat in [5.5, 12, 18.5] {
                dot(3.5, y, 1.5)
                line(8.5, y, 21.5, y)
            }
        case .sidebar:
            box(2, 4, 20, 16, 3.6)
            line(9.5, 4.5, 9.5, 19.5)
            line(5.1, 8.5, 6.6, 8.5)
            line(5.1, 12, 6.6, 12)
        case .folder:
            c.addPath(Self.folderPath)
            c.strokePath()
            line(4, 10, 20, 10)
        case .trash:
            line(3, 6, 21, 6)
            line(9.5, 2.6, 14.5, 2.6)
            c.move(to: .init(x: 5, y: 6))
            c.addLine(to: .init(x: 5.9, y: 18.3))
            c.addQuadCurve(to: .init(x: 9, y: 21.2), control: .init(x: 6, y: 21.2))
            c.addLine(to: .init(x: 15, y: 21.2))
            c.addQuadCurve(to: .init(x: 18.1, y: 18.3), control: .init(x: 18, y: 21.2))
            c.addLine(to: .init(x: 19, y: 6))
            c.strokePath()
            line(10, 10.5, 10, 16.7)
            line(14, 10.5, 14, 16.7)
        case .add:
            line(3.8, 12, 20.2, 12)
            line(12, 3.8, 12, 20.2)
        case .clock:
            c.strokeEllipse(in: CGRect(x: 3, y: 3, width: 18, height: 18))
            corner(12, 6.8, 12, 12, 15.5, 14.2)
        case .recurrence:
            for _ in 0..<2 {
                c.move(to: .init(x: 3, y: 11))
                c.addQuadCurve(to: .init(x: 7.6, y: 6.4), control: .init(x: 3, y: 6.4))
                c.addLine(to: .init(x: 20, y: 6.4))
                c.strokePath()
                corner(17, 3, 20.4, 6.4, 17, 9.8)
                c.translateBy(x: 24, y: 24)
                c.rotate(by: .pi)
            }
        case .back: corner(15.5, 4.5, 8, 12, 15.5, 19.5)
        case .forward: corner(8.5, 4.5, 16, 12, 8.5, 19.5)
        case .send:
            corner(5, 10.5, 12, 3.5, 19, 10.5)
            line(12, 4, 12, 20.5)
        case .expand, .collapse:
            for _ in 0..<2 {
                line(4, 4, 10, 10)
                if self == .expand { corner(4, 10, 4, 4, 10, 4) }
                else { corner(4, 10, 10, 10, 10, 4) }
                c.translateBy(x: 24, y: 24)
                c.rotate(by: .pi)
            }
        case .copy:
            box(8, 8, 13, 13, 3)
            c.move(to: .init(x: 4.6, y: 15))
            c.addQuadCurve(to: .init(x: 3, y: 12), control: .init(x: 3, y: 14.5))
            c.addLine(to: .init(x: 3, y: 6.5))
            c.addQuadCurve(to: .init(x: 6.5, y: 3), control: .init(x: 3, y: 3))
            c.addLine(to: .init(x: 12, y: 3))
            c.addQuadCurve(to: .init(x: 15, y: 4.6), control: .init(x: 14.5, y: 3))
            c.strokePath()
        case .keyboard:
            c.setLineWidth(1.7)
            box(2, 3.5, 20, 12.5, 3)
            for x: CGFloat in [5.6, 8.8, 12, 15.2, 18.4] { dot(x, 7.8, 0.95) }
            line(8.3, 12, 15.7, 12)
            corner(9, 19, 12, 21.5, 15, 19)
        case .ai:
            func star(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
                c.saveGState()
                c.translateBy(x: x, y: y)
                c.move(to: .init(x: 0, y: -radius))
                for _ in 0..<4 {
                    c.addCurve(to: .init(x: radius, y: 0), control1: .init(x: radius * 0.17, y: -radius * 0.25),
                               control2: .init(x: radius * 0.25, y: -radius * 0.17))
                    c.rotate(by: .pi / 2)
                }
                c.fillPath()
                c.restoreGState()
            }
            star(14, 14, 9.6)
            star(5, 6.3, 4.8)
            star(17.8, 3.2, 2.9)
        }
    }
}
