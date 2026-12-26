import SwiftUI

/// Transparent version of the white app tile. Coordinates are in the 1024 pt
/// master, with the origin at the top left. The AI face uses the same brackets.
enum BrandMarkArt {
    static let clearSpace: CGFloat = 0.95

    private static let left: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 280, y: 199))
        path.addCurve(to: CGPoint(x: 129, y: 512), control1: CGPoint(x: 184, y: 275), control2: CGPoint(x: 129, y: 390))
        path.addCurve(to: CGPoint(x: 280, y: 825), control1: CGPoint(x: 129, y: 634), control2: CGPoint(x: 184, y: 749))
        return path.copy(strokingWithWidth: 68, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }()

    private static let brackets: CGPath = {
        let pair = CGMutablePath()
        pair.addPath(left)
        pair.addPath(left, transform: .init(a: -1, b: 0, c: 0, d: 1, tx: 1024, ty: 0))
        return pair
    }()

    private static let stroke: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 257, y: 581))
        path.addCurve(to: CGPoint(x: 404, y: 432), control1: CGPoint(x: 310, y: 518), control2: CGPoint(x: 349, y: 432))
        path.addCurve(to: CGPoint(x: 554, y: 629), control1: CGPoint(x: 484, y: 432), control2: CGPoint(x: 468, y: 629))
        path.addCurve(to: CGPoint(x: 737, y: 369), control1: CGPoint(x: 618, y: 629), control2: CGPoint(x: 664, y: 472))
        return path.copy(strokingWithWidth: 87, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }()

    static func path(in rect: CGRect, brush: Bool = false, pulse: CGFloat = 0) -> CGPath {
        let side = min(rect.width, rect.height)
        // Pulse vertically only, retaining the clear gap at both tips.
        var transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: side / 1024, y: side / 1024 * (brush ? 1 + 0.15 * pulse : 1))
            .translatedBy(x: -512, y: -512)
        return (brush ? stroke : brackets).copy(using: &transform)!
    }

    static func ink(dark: Bool) -> Color {
        dark ? Color(white: 0.96) : Color(red: 56/255, green: 59/255, blue: 64/255)
    }

    static func blues(dark: Bool) -> [Color] {
        dark ? [Color(red: 0.33, green: 0.53, blue: 1), Color(red: 0.26, green: 0.76, blue: 1)]
             : [Color(red: 0, green: 0.31, blue: 0.88), Color(red: 0, green: 0.49, blue: 0.97)]
    }

    private static let gradients = [false, true].map { dark in
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                   colors: blues(dark: dark).compactMap(\.cgColor) as CFArray, locations: nil)
    }

    static func draw(in context: CGContext, rect: CGRect, dark: Bool, template: Bool = false, pulse: CGFloat = 0) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(path(in: rect))
        let mono = CGColor(gray: template || !dark ? 0 : 1, alpha: 1)
        context.setFillColor(template ? mono : (ink(dark: dark).cgColor ?? mono))
        context.fillPath()
        context.addPath(path(in: rect, brush: true, pulse: pulse))
        guard !template, let gradient = gradients[dark ? 1 : 0] else {
            context.fillPath()
            return
        }
        context.clip()
        let dx = min(rect.width, rect.height) * 0.24
        context.drawLinearGradient(gradient, start: .init(x: rect.midX - dx, y: rect.midY),
                                   end: .init(x: rect.midX + dx, y: rect.midY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}

struct BrandMark: View {
    var pulse: CGFloat = 0
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        let dark = appearance == .dark
        Canvas { context, size in
            context.withCGContext {
                BrandMarkArt.draw(in: $0, rect: CGRect(origin: .zero, size: size), dark: dark, pulse: pulse)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
