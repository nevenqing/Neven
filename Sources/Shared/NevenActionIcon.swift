import SwiftUI

/// A single set of template images for SwiftUI, native toolbar menus and AppKit.
/// Colors belong to the control. Geometry and optical padding belong to the glyph.
enum NevenActionIcon: String, CaseIterable {
    case format = "textformat", checklist, table = "tablecells", attachment = "paperclip"
    case more = "ellipsis", close = "xmark", search = "magnifyingglass", calendar
    case filter = "line.3.horizontal.decrease", menu = "line.3.horizontal", list = "list.bullet"
    case sidebar = "sidebar.left", folder, trash, add = "plus", clock, bell, recurrence = "repeat"
    case back = "chevron.left", forward = "chevron.right", send = "arrow.up"
    case expand = "arrow.up.left.and.arrow.down.right", collapse = "arrow.down.right.and.arrow.up.left"
    case copy = "doc.on.doc", keyboard = "keyboard.chevron.compact.down"

    case home = "house", cloud = "icloud", watch = "applewatch", sources = "tray.and.arrow.down"
    case messages = "bubble.left.and.bubble.right", settings = "gearshape", shortcuts = "keyboard"
    case terminal, adjust = "slider.horizontal.3", chart = "chart.bar", compose = "square.and.pencil"
    case clipboard, history = "clock.arrow.circlepath", link, archive = "archivebox", document = "doc"
    case folderAdd = "folder.badge.plus", folderRemove = "folder.badge.minus", sectionAdd = "rectangle.stack.badge.plus"
    case photo, camera, video = "film", microphone = "mic", waveform, island = "capsule", tray
    case grid = "square.grid.2x2", stack = "square.stack", work = "briefcase", life = "cup.and.saucer"
    case plane = "paperplane", message = "bubble.left", undo = "arrow.uturn.backward"
    case check = "checkmark", done = "checkmark.circle", clear = "xmark.circle", remove = "minus.circle"
    case warning = "exclamationmark.circle", up = "chevron.up", down = "chevron.down"
    case external = "arrow.up.right", insert = "arrow.up.left", timer, paragraph = "text.alignleft"
    case indent = "increase.indent", outdent = "decrease.indent", source = "chevron.left.forwardslash.chevron.right"
    case title = "textformat.size.larger", heading = "textformat.size.smaller", bold, italic
    case selector = "chevron.up.chevron.down", tag, pin = "pin.fill", flag = "flag.checkered"
    case rowAdd = "rectangle.badge.plus", columnAdd = "rectangle.portrait.badge.plus"
    case rowRemove = "rectangle.badge.minus", columnRemove = "rectangle.portrait.badge.minus", cut = "scissors"
    case numbered = "list.number", lock, documentSearch = "doc.text.magnifyingglass"

    case cloudOffline = "icloud.slash"
    case phone = "iphone", desktop = "desktopcomputer", info = "info.circle", location = "mappin.and.ellipse"
    case map, idea = "lightbulb", web = "globe", priority = "flag.fill", palette = "paintpalette"
    case week = "calendar.day.timeline.left", schedule = "calendar.badge.clock", grip = "circle.grid.2x2.fill"
    case record = "record.circle", play = "play.fill", pause = "pause.fill", stop = "stop.fill"
    case refresh = "arrow.clockwise", sun = "sun.max", checked = "checkmark.circle.fill", empty = "circle"
    case boxEmpty = "square", boxDone = "checkmark.square", boxChecked = "checkmark.square.fill"
    case tap = "hand.tap", meal = "fork.knife", moon, skip = "forward.end", replay = "arrow.counterclockwise"
    case dayWave = "waveform.circle", dayPause = "pause.circle"
    case cloudWarning = "exclamationmark.icloud"
    case screenshot = "viewfinder", share = "square.and.arrow.up", command, drag = "cursorarrow"
    case quote = "text.quote", person, group = "person.2", meeting = "video"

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
        draw(in: context, ink: CGColor(gray: 0, alpha: 1))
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

    @MainActor func button(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) { label(title) }
    }

    // Older records and system surfaces may use alternate names for the same action.
    static func resolve(_ name: String) -> Self? {
        switch name {
        case "doc.text", "doc.richtext": .document
        case "doc.on.clipboard": .clipboard
        case "photo.on.rectangle", "photo.on.rectangle.angled": .photo
        case "mappin": .location
        case "cloud": .cloud
        case "bubble.left.fill": .message
        case "bubble.left.and.bubble.right.fill": .messages
        case "paperplane.fill": .plane
        case "flag": .flag
        case "quote.opening": .quote
        case "chevron.backward": .back
        case "chevron.forward": .forward
        default: Self(rawValue: name)
        }
    }

    /// Dynamic symbols may also describe media types or system states.
    @MainActor static func named(_ name: String, size: Int = Self.side) -> Image {
        Self.resolve(name)?.image(size) ?? Image(systemName: name).renderingMode(.template)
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

    static let trayPath: CGPath = {
        let path = CGMutablePath()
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
        return path
    }()

    /// The caller supplies a 24-unit, top-left canvas. Some masks cut out the
    /// underlying pixels, so only stroke-only artwork is used over live content.
    func draw(in c: CGContext, ink: CGColor) {
        c.setLineWidth(1.95)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setStrokeColor(ink)
        c.setFillColor(ink)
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
        case .screenshot, .command:
            for _ in 0..<4 {
                if self == .screenshot {
                    c.move(to: .init(x: 3, y: 8))
                    c.addArc(tangent1End: .init(x: 3, y: 3), tangent2End: .init(x: 8, y: 3), radius: 3)
                    c.addLine(to: .init(x: 8, y: 3))
                } else {
                    c.move(to: .init(x: 9, y: 15))
                    c.addArc(center: .init(x: 6, y: 6), radius: 3, startAngle: 0, endAngle: -1.5 * .pi, clockwise: true)
                    c.addLine(to: .init(x: 9, y: 9))
                }
                c.strokePath()
                c.translateBy(x: 24, y: 0)
                c.rotate(by: .pi / 2)
            }
            if self == .screenshot { c.strokeEllipse(in: .init(x: 8.5, y: 8.5, width: 7, height: 7)) }
        case .share:
            corner(8.2, 6.4, 12, 2.5, 15.8, 6.4)
            line(12, 2.5, 12, 14.5)
            c.move(to: .init(x: 7.3, y: 10))
            c.addArc(tangent1End: .init(x: 4, y: 10), tangent2End: .init(x: 4, y: 21), radius: 2.6)
            c.addArc(tangent1End: .init(x: 4, y: 21), tangent2End: .init(x: 20, y: 21), radius: 2.6)
            c.addArc(tangent1End: .init(x: 20, y: 21), tangent2End: .init(x: 20, y: 10), radius: 2.6)
            c.addArc(tangent1End: .init(x: 20, y: 10), tangent2End: .init(x: 16.7, y: 10), radius: 2.6)
            c.addLine(to: .init(x: 16.7, y: 10))
            c.strokePath()
        case .drag:
            c.addLines(between: [.init(x: 4, y: 2.8), .init(x: 20, y: 12), .init(x: 13.3, y: 13.2),
                                 .init(x: 17.1, y: 19.2), .init(x: 13.5, y: 21.3), .init(x: 10, y: 15.1),
                                 .init(x: 5.5, y: 20)])
            c.closePath()
            c.strokePath()
        case .quote:
            for x: CGFloat in [5, 10] {
                dot(x, 5, 1.65)
                line(x + 1, 6, x - 0.5, 8.5)
            }
            line(15.5, 6, 21, 6)
            line(3, 13, 21, 13)
            line(3, 19, 16, 19)
        case .person, .group:
            let center: CGFloat = self == .person ? 12 : 9
            c.strokeEllipse(in: .init(x: center - 3.9, y: 3, width: 7.8, height: 7.8))
            c.move(to: .init(x: center - 6.8, y: 20.5))
            c.addCurve(to: .init(x: center + 6.8, y: 20.5), control1: .init(x: center - 6.8, y: 12.1),
                       control2: .init(x: center + 6.8, y: 12.1))
            c.closePath()
            c.strokePath()
            if self == .group {
                c.move(to: .init(x: 16.4, y: 4.3))
                c.addCurve(to: .init(x: 16.4, y: 10.5), control1: .init(x: 20.2, y: 4.3), control2: .init(x: 20.2, y: 10.5))
                c.move(to: .init(x: 17.5, y: 14))
                c.addQuadCurve(to: .init(x: 21.6, y: 19.5), control: .init(x: 21.6, y: 15))
                c.addLine(to: .init(x: 19.5, y: 19.5))
                c.strokePath()
            }
        case .meeting:
            box(2.5, 5.3, 12, 13.4, 3)
            c.addLines(between: [.init(x: 14.5, y: 10.5), .init(x: 21.5, y: 6.4),
                                 .init(x: 21.5, y: 17.6), .init(x: 14.5, y: 13.5)])
            c.strokePath()
        case .cloudOffline:
            drawSettingsCloudSlash(in: c, ink: ink)
        case .cloudWarning:
            Self.cloud.drawSettings(in: c)
            line(12, 9, 12, 12.2)
            dot(12, 15.3, 1.05)
        case .tap:
            // Single outline keeps the palm legible down to menu size.
            c.setLineWidth(1.8)
            c.addArc(center: .init(x: 9.5, y: 7.1), radius: 5, startAngle: 0.83 * .pi, endAngle: 1.97 * .pi, clockwise: false)
            c.strokePath()
            c.move(to: .init(x: 7.7, y: 14.3))
            c.addArc(center: .init(x: 9.5, y: 7.5), radius: 1.8, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            c.addLine(to: .init(x: 11.3, y: 10))
            c.addLine(to: .init(x: 17.8, y: 11.5))
            c.addQuadCurve(to: .init(x: 20, y: 14.3), control: .init(x: 20, y: 12))
            c.addLine(to: .init(x: 19.4, y: 19.1))
            c.addQuadCurve(to: .init(x: 16.8, y: 21.5), control: .init(x: 19.1, y: 21.5))
            c.addLine(to: .init(x: 11, y: 21.5))
            c.addQuadCurve(to: .init(x: 8.3, y: 20.3), control: .init(x: 9.4, y: 21.5))
            c.addLine(to: .init(x: 4.3, y: 15.6))
            c.addCurve(to: .init(x: 6.6, y: 13.3), control1: .init(x: 2.7, y: 13.7), control2: .init(x: 5, y: 11.8))
            c.closePath()
            c.strokePath()
        case .meal:
            c.move(to: .init(x: 3.6, y: 3))
            c.addArc(center: .init(x: 7, y: 8), radius: 3.4, startAngle: .pi, endAngle: 0, clockwise: true)
            c.addLine(to: .init(x: 10.4, y: 3))
            c.strokePath()
            line(7, 3, 7, 21)
            c.move(to: .init(x: 19.5, y: 21))
            c.addLine(to: .init(x: 19.5, y: 3))
            c.addQuadCurve(to: .init(x: 14.5, y: 14), control: .init(x: 14.5, y: 5.2))
            c.addLine(to: .init(x: 19.5, y: 14))
            c.strokePath()
        case .moon:
            c.move(to: .init(x: 10, y: 3))
            c.addCurve(to: .init(x: 21, y: 14), control1: .init(x: 7.6, y: 10), control2: .init(x: 14, y: 16.4))
            c.addCurve(to: .init(x: 10, y: 3), control1: .init(x: 16.9, y: 28.3), control2: .init(x: -4.3, y: 7.1))
            c.closePath()
            c.strokePath()
        case .skip:
            c.addLines(between: [.init(x: 4, y: 5), .init(x: 15, y: 12), .init(x: 4, y: 19)])
            c.closePath()
            c.drawPath(using: .fillStroke)
            line(19, 4.5, 19, 19.5)
        case .empty:
            c.strokeEllipse(in: .init(x: 2.8, y: 2.8, width: 18.4, height: 18.4))
        case .boxEmpty, .boxDone, .boxChecked, .checked:
            if self == .boxEmpty || self == .boxDone {
                box(3, 3, 18, 18, 4.5)
                if self == .boxEmpty { return }
            } else {
                if self == .checked { dot(12, 12, 10) }
                else { c.addPath(CGPath(roundedRect: .init(x: 2, y: 2, width: 20, height: 20),
                                        cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)); c.fillPath() }
                c.setBlendMode(.clear)
                c.setLineWidth(2.2)
            }
            corner(7.2, 12, 10.5, 15.3, 17, 8.6)
        case .info:
            c.strokeEllipse(in: .init(x: 2.8, y: 2.8, width: 18.4, height: 18.4))
            dot(12, 7.7, 1.2)
            line(12, 11.3, 12, 16.3)
        case .location:
            c.move(to: .init(x: 12, y: 18))
            c.addCurve(to: .init(x: 5.4, y: 9), control1: .init(x: 10, y: 16.2), control2: .init(x: 5.4, y: 12.9))
            c.addArc(center: .init(x: 12, y: 9), radius: 6.6, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            c.addCurve(to: .init(x: 12, y: 18), control1: .init(x: 18.6, y: 12.9), control2: .init(x: 14, y: 16.2))
            c.closePath()
            c.strokePath()
            dot(12, 9, 2.1)
            line(7.8, 21.5, 16.2, 21.5)
        case .map:
            c.addLines(between: [.init(x: 2.5, y: 5), .init(x: 9, y: 3), .init(x: 15, y: 5.5),
                                 .init(x: 21.5, y: 3.5), .init(x: 21.5, y: 19), .init(x: 15, y: 21),
                                 .init(x: 9, y: 18.5), .init(x: 2.5, y: 20.5)])
            c.closePath()
            c.strokePath()
            line(9, 3.8, 9, 18)
            line(15, 6.5, 15, 20)
        case .idea:
            c.move(to: .init(x: 9, y: 17.6))
            c.addCurve(to: .init(x: 5, y: 9.6), control1: .init(x: 9, y: 15), control2: .init(x: 5, y: 14))
            c.addArc(center: .init(x: 12, y: 9.6), radius: 7, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            c.addCurve(to: .init(x: 15, y: 17.6), control1: .init(x: 19, y: 14), control2: .init(x: 15, y: 15))
            c.closePath()
            c.strokePath()
            line(10, 21.2, 14, 21.2)
        case .web:
            c.strokeEllipse(in: .init(x: 2.7, y: 2.7, width: 18.6, height: 18.6))
            c.setLineWidth(1.65)
            c.strokeEllipse(in: .init(x: 8.2, y: 2.7, width: 7.6, height: 18.6))
            line(3, 12, 21, 12)
        case .phone:
            box(5.7, 2, 12.6, 20, 3.4)
            line(10.4, 5.1, 13.6, 5.1)
            line(10.1, 18.9, 13.9, 18.9)
        case .desktop:
            box(2, 3.5, 20, 13, 3.1)
            line(12, 16.6, 12, 20.5)
            line(8.5, 20.5, 15.5, 20.5)
        case .priority:
            line(5, 3.2, 5, 21.3)
            c.move(to: .init(x: 5, y: 4))
            c.addCurve(to: .init(x: 20, y: 4), control1: .init(x: 11, y: -0.6), control2: .init(x: 13, y: 8.6))
            c.addLine(to: .init(x: 20, y: 14.5))
            c.addCurve(to: .init(x: 5, y: 14.5), control1: .init(x: 13, y: 19.1), control2: .init(x: 11, y: 9.9))
            c.closePath()
            c.fillPath()
        case .week, .schedule:
            box(3, 3, 18, 18, 4.5)
            line(3.5, 7.5, 20.5, 7.5)
            if self == .week {
                line(7.5, 11.3, 7.5, 17.2)
                line(12, 11.3, 12, 14.2)
                line(16.5, 13.8, 16.5, 17.2)
            } else {
                c.setBlendMode(.clear)
                dot(16.3, 16.2, 8)
                c.setBlendMode(.normal)
                c.setLineWidth(1.75)
                c.strokeEllipse(in: .init(x: 10.7, y: 10.6, width: 11.2, height: 11.2))
                corner(16.3, 13.5, 16.3, 16.2, 18.1, 17.5)
            }
        case .palette:
            c.move(to: .init(x: 21.5, y: 11))
            c.addCurve(to: .init(x: 12, y: 2.6), control1: .init(x: 21.5, y: 6), control2: .init(x: 17, y: 2.6))
            c.addArc(center: .init(x: 12, y: 12), radius: 9.4, startAngle: -.pi/2, endAngle: -1.5 * .pi, clockwise: true)
            c.addCurve(to: .init(x: 14, y: 17.7), control1: .init(x: 14.7, y: 21.4), control2: .init(x: 14.8, y: 20))
            c.addCurve(to: .init(x: 17, y: 14.6), control1: .init(x: 13, y: 15.6), control2: .init(x: 14, y: 14.6))
            c.addQuadCurve(to: .init(x: 21.5, y: 11), control: .init(x: 21.5, y: 14.6))
            c.strokePath()
            dot(7.2, 14.1, 1.4)
            dot(7.9, 9, 1.4)
            dot(12.5, 7, 1.4)
            dot(16.9, 9.5, 1.4)
        case .grip:
            for y: CGFloat in [8, 16] { for x: CGFloat in [8, 16] { dot(x, y, 2) } }
        case .record:
            c.strokeEllipse(in: .init(x: 2.8, y: 2.8, width: 18.4, height: 18.4))
            dot(12, 12, 5.1)
        case .stop, .pause:
            let bars: [CGFloat] = self == .pause ? [5, 14.4] : [4]
            for x in bars {
                c.addPath(CGPath(roundedRect: .init(x: x, y: 4, width: self == .pause ? 4.6 : 16, height: 16),
                                 cornerWidth: 2, cornerHeight: 2, transform: nil))
                c.fillPath()
            }
        case .play:
            c.addLines(between: [.init(x: 6, y: 4.3), .init(x: 19.5, y: 12), .init(x: 6, y: 19.7)])
            c.closePath()
            c.drawPath(using: .fillStroke)
        case .refresh, .replay:
            if self == .replay { c.translateBy(x: 24, y: 0); c.scaleBy(x: -1, y: 1) }
            c.addArc(center: .init(x: 12, y: 12), radius: 8.7, startAngle: -0.03, endAngle: 1.79 * .pi, clockwise: false)
            c.strokePath()
            corner(18.9, 2.3, 18.9, 7.5, 13.7, 7.5)
        case .sun:
            c.strokeEllipse(in: .init(x: 6.7, y: 6.7, width: 10.6, height: 10.6))
            c.translateBy(x: 12, y: 12)
            for _ in 0..<8 {
                line(0, -10.2, 0, -8.5)
                c.rotate(by: .pi / 4)
            }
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
        case .bell:
            c.move(to: .init(x: 5.6, y: 9))
            c.addCurve(to: .init(x: 18.4, y: 9), control1: .init(x: 5.6, y: 0.8), control2: .init(x: 18.4, y: 0.8))
            c.addQuadCurve(to: .init(x: 20.1, y: 15.6), control: .init(x: 18.4, y: 13))
            c.addQuadCurve(to: .init(x: 19, y: 17.3), control: .init(x: 20.8, y: 17.3))
            c.addLine(to: .init(x: 5, y: 17.3))
            c.addQuadCurve(to: .init(x: 3.9, y: 15.6), control: .init(x: 3.2, y: 17.3))
            c.addQuadCurve(to: .init(x: 5.6, y: 9), control: .init(x: 5.6, y: 13))
            c.strokePath()
            c.move(to: .init(x: 10.2, y: 20.3))
            c.addQuadCurve(to: .init(x: 13.8, y: 20.3), control: .init(x: 12, y: 22))
            c.strokePath()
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
        case .home, .cloud, .watch, .sources, .messages, .settings, .shortcuts:
            drawSettings(in: c)
        case .up: corner(5.5, 15, 12, 8.5, 18.5, 15)
        case .down: corner(5.5, 9, 12, 15.5, 18.5, 9)
        case .external, .insert:
            if self == .insert { c.translateBy(x: 24, y: 0); c.scaleBy(x: -1, y: 1) }
            line(5, 19, 19, 5)
            corner(7.5, 5, 19, 5, 19, 16.5)
        case .clear, .done, .remove, .warning:
            c.strokeEllipse(in: CGRect(x: 2.8, y: 2.8, width: 18.4, height: 18.4))
            switch self {
            case .clear:
                line(8.8, 8.8, 15.2, 15.2)
                line(8.8, 15.2, 15.2, 8.8)
            case .done: corner(7.7, 12, 10.8, 15.1, 16.7, 8.7)
            case .remove: line(7.8, 12, 16.2, 12)
            default:
                line(12, 7.5, 12, 12.5)
                dot(12, 16.2, 1.18)
            }
        case .check:
            c.setLineWidth(2.35)
            corner(4, 12.5, 9.5, 18, 20, 6.5)
        case .terminal:
            box(2, 4, 20, 16, 3.5)
            corner(6, 9, 9, 12, 6, 15)
            line(12.5, 15.5, 17.5, 15.5)
        case .adjust:
            for (x, y): (CGFloat, CGFloat) in [(8, 5), (16, 12), (9, 19)] {
                line(3, y, x-2.3, y)
                c.strokeEllipse(in: .init(x: x-2.3, y: y-2.3, width: 4.6, height: 4.6))
                line(x+2.3, y, 21, y)
            }
        case .chart:
            box(3, 12, 4, 8, 1.5)
            box(10, 4, 4, 16, 1.5)
            box(17, 8, 4, 12, 1.5)
        case .compose:
            c.move(to: .init(x: 12, y: 4))
            c.addLine(to: .init(x: 7, y: 4))
            c.addQuadCurve(to: .init(x: 3, y: 8), control: .init(x: 3, y: 4))
            c.addLine(to: .init(x: 3, y: 17))
            c.addQuadCurve(to: .init(x: 7, y: 21), control: .init(x: 3, y: 21))
            c.addLine(to: .init(x: 16, y: 21))
            c.addQuadCurve(to: .init(x: 20, y: 17), control: .init(x: 20, y: 21))
            c.addLine(to: .init(x: 20, y: 12))
            c.strokePath()
            c.addLines(between: [.init(x: 9, y: 15), .init(x: 10, y: 11), .init(x: 18.5, y: 2.5),
                                 .init(x: 21.5, y: 5.5), .init(x: 13, y: 14)])
            c.closePath()
            c.strokePath()
        case .clipboard:
            box(4, 4.7, 16, 17, 3)
            c.clear(.init(x: 8, y: 3, width: 8, height: 4))
            box(8, 2.3, 8, 4.8, 2)
            line(8.5, 12, 15.5, 12)
            line(8.5, 16, 13, 16)
        case .history:
            c.addArc(center: .init(x: 12, y: 12), radius: 9, startAngle: .pi * 0.78, endAngle: -.pi * 0.93, clockwise: true)
            c.strokePath()
            corner(2.5, 4.7, 3.3, 10, 8.5, 9)
            corner(12, 7.5, 12, 12, 15.4, 14.5)
        case .link:
            c.translateBy(x: 12, y: 12)
            c.rotate(by: -.pi/4)
            for _ in 0..<2 {
                c.move(to: .init(x: -1.7, y: -4.5))
                c.addLine(to: .init(x: -6.5, y: -4.5))
                c.addArc(center: .init(x: -6.5, y: 0), radius: 4.5, startAngle: -.pi/2, endAngle: -.pi*1.5, clockwise: true)
                c.addLine(to: .init(x: -1.7, y: 4.5))
                c.strokePath()
                c.rotate(by: .pi)
            }
            line(-5, 0, 5, 0)
        case .archive:
            box(4, 9, 16, 12, 3)
            box(2.5, 3.5, 19, 5.5, 2)
            line(10, 13.5, 14, 13.5)
        case .document, .documentSearch:
            box(5, 3, 14, 18, 3)
            line(9, 9, 15, 9)
            if self == .document { line(9, 13.5, 13, 13.5) }
            else {
                c.clear(.init(x: 10, y: 11, width: 12, height: 12))
                c.strokeEllipse(in: .init(x: 11.5, y: 12, width: 7.5, height: 7.5))
                line(18, 18.5, 21.3, 21.8)
            }
        case .folderAdd, .folderRemove, .sectionAdd:
            if self == .sectionAdd {
                box(2.5, 8, 18, 13, 3)
                line(5.5, 4, 18, 4)
            } else {
                c.addPath(Self.folderPath)
                c.strokePath()
            }
            c.clear(.init(x: 11, y: 11, width: 12, height: 12))
            line(13, 17.5, 21.5, 17.5)
            if self != .folderRemove { line(17.25, 13.25, 17.25, 21.75) }
        case .tray:
            c.addPath(Self.trayPath)
            c.strokePath()
            corner(4, 12, 8, 12, 10, 14.5)
            line(10, 14.5, 14, 14.5)
            corner(14, 14.5, 16, 12, 20, 12)
        case .photo:
            box(3, 4, 18, 16, 3.5)
            dot(8, 9, 1.6)
            corner(4.5, 17.5, 9, 13, 11, 15)
            corner(11, 15, 16, 10, 20, 14)
        case .camera:
            box(2, 6.5, 20, 14.5, 3.5)
            line(9, 3, 15, 3)
            c.strokeEllipse(in: .init(x: 8.5, y: 10.25, width: 7, height: 7))
        case .video:
            box(2.5, 4, 19, 16, 3.5)
            c.addLines(between: [.init(x: 10, y: 8), .init(x: 16, y: 12), .init(x: 10, y: 16)])
            c.fillPath()
        case .dayWave, .dayPause:
            // Leave the top and bottom open like the brand's brackets. A
            // closed ring would duplicate the circular complication bezel.
            for sign: CGFloat in [-1, 1] {
                let edge = 12 + 6.2 * sign
                let outer = 12 + 11.4 * sign
                c.move(to: .init(x: edge, y: 3.6))
                c.addCurve(to: .init(x: edge, y: 20.4), control1: .init(x: outer, y: 8),
                           control2: .init(x: outer, y: 16))
                c.strokePath()
            }
            if self == .dayPause {
                line(9.7, 7.7, 9.7, 16.3)
                line(14.3, 7.7, 14.3, 16.3)
            } else {
                line(7.7, 9.5, 7.7, 14.5)
                line(12, 6.2, 12, 17.8)
                line(16.3, 8.6, 16.3, 15.4)
            }
        case .microphone:
            box(8.5, 2, 7, 12, 3.5)
            c.addArc(center: .init(x: 12, y: 10.5), radius: 7, startAngle: 0, endAngle: .pi, clockwise: false)
            c.strokePath()
            line(12, 17.5, 12, 22)
        case .waveform:
            for (x, half): (CGFloat, CGFloat) in [(3, 2), (7.5, 6), (12, 9.5), (16.5, 5), (21, 2)] {
                line(x, 12-half, x, 12+half)
            }
        case .island:
            box(2, 6.5, 20, 11, 5.5)
            dot(16.5, 12, 1.6)
        case .grid:
            for x: CGFloat in [3, 13.8] {
                for y: CGFloat in [3, 13.8] { box(x, y, 7.2, 7.2, 2) }
            }
        case .stack:
            box(3, 10, 18, 11, 3)
            line(5.5, 6.5, 18.5, 6.5)
            line(8, 3, 16, 3)
        case .work:
            box(8, 3, 8, 4, 1.7)
            box(2.5, 7, 19, 13.5, 3)
            line(3, 12.5, 21, 12.5)
            line(12, 12.5, 12, 15)
        case .life:
            c.addArc(center: .init(x: 17, y: 10), radius: 4, startAngle: -.pi/2, endAngle: .pi/2, clockwise: false)
            c.strokePath()
            box(3, 5, 14, 12, 4)
            line(4, 20.5, 18, 20.5)
        case .plane:
            c.addLines(between: [.init(x: 2, y: 10.5), .init(x: 21.5, y: 2.5), .init(x: 15, y: 22), .init(x: 10.5, y: 14)])
            c.closePath()
            c.strokePath()
            line(10.5, 14, 21.5, 2.5)
        case .message:
            box(2.5, 4, 19, 14, 4)
            c.clear(.init(x: 6, y: 16.5, width: 5, height: 3))
            corner(6, 18, 6, 21.5, 11, 18)
        case .undo:
            corner(8.5, 4.5, 3, 10, 8.5, 15.5)
            c.move(to: .init(x: 3, y: 10))
            c.addLine(to: .init(x: 13.5, y: 10))
            c.addQuadCurve(to: .init(x: 21, y: 18), control: .init(x: 21, y: 10))
            c.strokePath()
        case .timer:
            c.strokeEllipse(in: .init(x: 4, y: 5.5, width: 16, height: 16))
            line(10, 2, 14, 2)
            line(18, 8, 20, 6)
            line(12, 13.5, 15, 10.5)
        case .paragraph, .numbered, .indent, .outdent:
            let inset: CGFloat = self == .paragraph ? 3 : 10
            line(inset, 5, 21, 5)
            line(inset, 12, 21, 12)
            line(inset, 19, 17, 19)
            if self == .numbered {
                c.setLineWidth(1.6)
                corner(3, 5, 5, 3.5, 5, 9)
                c.move(to: .init(x: 2.8, y: 15.5))
                c.addCurve(to: .init(x: 3, y: 20.5), control1: .init(x: 5.8, y: 11.5), control2: .init(x: 9, y: 16))
                c.addLine(to: .init(x: 6.7, y: 20.5))
                c.strokePath()
            } else if self == .indent { corner(3, 9, 6, 12, 3, 15) }
            else if self == .outdent { corner(6, 9, 3, 12, 6, 15) }
        case .rowAdd, .columnAdd, .rowRemove, .columnRemove:
            let column = self == .columnAdd || self == .columnRemove
            box(2.5, 3.5, 18, 16, 2.8)
            if column { line(10, 4, 10, 19) } else { line(3, 10, 20, 10) }
            c.clear(.init(x: 12, y: 12, width: 11, height: 11))
            line(13.5, 17.5, 21.5, 17.5)
            if self == .rowAdd || self == .columnAdd { line(17.5, 13.5, 17.5, 21.5) }
        case .cut:
            for y: CGFloat in [3, 14] {
                c.strokeEllipse(in: CGRect(x: 2.5, y: y, width: 7, height: 7))
            }
            line(9, 8.5, 21.5, 18.5)
            line(9, 15.5, 21.5, 5.5)
        case .selector:
            corner(7, 8, 12, 3, 17, 8)
            corner(7, 16, 12, 21, 17, 16)
        case .title, .heading:
            if self == .heading {
                c.translateBy(x: 3, y: 3)
                c.scaleBy(x: 0.75, y: 0.75)
                c.setLineWidth(2.6)
            }
            corner(4, 20, 12, 4, 20, 20)
            line(7, 14, 17, 14)
        case .bold:
            c.setLineWidth(3.1)
            c.move(to: .init(x: 7, y: 4.5))
            c.addLine(to: .init(x: 13, y: 4.5))
            c.addArc(center: .init(x: 13, y: 8), radius: 3.5, startAngle: -.pi/2, endAngle: .pi/2, clockwise: false)
            c.addLine(to: .init(x: 7, y: 11.5))
            c.addArc(center: .init(x: 13.5, y: 15.5), radius: 4, startAngle: -.pi/2, endAngle: .pi/2, clockwise: false)
            c.addLine(to: .init(x: 7, y: 19.5))
            c.closePath()
            c.strokePath()
        case .italic:
            line(11, 4, 20, 4)
            line(4, 20, 13, 20)
            line(15.5, 4, 8.5, 20)
        case .tag:
            c.addLines(between: [.init(x: 3, y: 3), .init(x: 12, y: 3), .init(x: 21.5, y: 12.5),
                                 .init(x: 12.5, y: 21.5), .init(x: 3, y: 12)])
            c.closePath()
            c.strokePath()
            dot(8, 8, 1.45)
        case .pin:
            c.translateBy(x: 12, y: 12)
            c.rotate(by: .pi/4)
            line(-5, -8, 5, -8)
            c.addLines(between: [.init(x: -3.5, y: -8), .init(x: -3.5, y: -1), .init(x: -7, y: 2),
                                 .init(x: 7, y: 2), .init(x: 3.5, y: -1), .init(x: 3.5, y: -8)])
            c.strokePath()
            line(0, 2, 0, 10)
        case .flag:
            line(5, 3, 5, 21)
            c.move(to: .init(x: 5, y: 4))
            c.addCurve(to: .init(x: 20, y: 4), control1: .init(x: 11, y: 0), control2: .init(x: 14, y: 8))
            c.addLine(to: .init(x: 20, y: 14))
            c.addCurve(to: .init(x: 5, y: 14), control1: .init(x: 14, y: 18), control2: .init(x: 11, y: 10))
            c.strokePath()
        case .source:
            corner(7, 7, 2, 12, 7, 17)
            corner(17, 7, 22, 12, 17, 17)
            line(14, 4, 10, 20)
        case .lock:
            box(4.5, 10, 15, 11, 3)
            c.addArc(center: .init(x: 12, y: 7.5), radius: 4.5, startAngle: .pi, endAngle: 0, clockwise: false)
            c.strokePath()
            line(7.5, 7.5, 7.5, 10)
            line(16.5, 7.5, 16.5, 10)
            line(12, 14.5, 12, 16.5)
        }
    }

    private func drawSettingsCloudSlash(in c: CGContext, ink: CGColor) {
        Self.cloud.drawSettings(in: c)
        for pass in 0...1 {
            c.setBlendMode(pass == 0 ? .clear : .normal)
            c.setStrokeColor(ink)
            c.setLineWidth(pass == 0 ? 5 : 1.95)
            c.move(to: .init(x: 4, y: 3))
            c.addLine(to: .init(x: 20, y: 21))
            c.strokePath()
        }
    }

    private func drawSettings(in c: CGContext) {
        var path = Path()
        func line(_ points: CGPoint...) { path.addLines(points) }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            path.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: height),
                                cornerSize: CGSize(width: radius, height: radius))
        }
        switch self {
        case .home:
            line(.init(x: 2, y: 10.5), .init(x: 12, y: 2.5), .init(x: 22, y: 10.5))
            path.move(to: .init(x: 4.5, y: 8.5))
            path.addLine(to: .init(x: 4.5, y: 18.5))
            path.addQuadCurve(to: .init(x: 7, y: 21), control: .init(x: 4.5, y: 21))
            path.addLine(to: .init(x: 17, y: 21))
            path.addQuadCurve(to: .init(x: 19.5, y: 18.5), control: .init(x: 19.5, y: 21))
            path.addLine(to: .init(x: 19.5, y: 8.5))
            line(.init(x: 12, y: 21), .init(x: 12, y: 14.5))
        case .cloud:
            path.move(to: .init(x: 6.5, y: 19))
            path.addCurve(to: .init(x: 6.2, y: 10), control1: .init(x: 0.5, y: 19), control2: .init(x: 0.3, y: 10.5))
            path.addCurve(to: .init(x: 18.5, y: 11), control1: .init(x: 7.5, y: 2.3), control2: .init(x: 18.3, y: 3.3))
            path.addCurve(to: .init(x: 18, y: 19), control1: .init(x: 23.6, y: 11.7), control2: .init(x: 23.3, y: 19))
            path.closeSubpath()
        case .watch:
            box(5, 5, 13.5, 14, 4)
            line(.init(x: 8, y: 2), .init(x: 15.5, y: 2))
            line(.init(x: 8, y: 22), .init(x: 15.5, y: 22))
            line(.init(x: 20.5, y: 9), .init(x: 20.5, y: 11))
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
        case .messages:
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
        case .settings:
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
                    c.fillEllipse(in: CGRect(x: x - 0.95, y: y - 0.95, width: 1.9, height: 1.9))
                }
            }
            line(.init(x: 8, y: 15.5), .init(x: 16, y: 15.5))
        default:
            return
        }
        c.addPath(path.cgPath)
        c.strokePath()
    }
}
