import SwiftUI

/// In-app artwork only. System icons keep their own background and depth.
enum BrandMarkArt {
    static let dotRatio: CGFloat = 61 / 320
    static let clearSpace: CGFloat = 0.90

    // Use the same tapered curves as the 320-unit icon master, without its tile.
    private static let left: CGPath = {
        let left = CGMutablePath()
        let a = atan2(CGFloat(8.94), CGFloat(-5.88))
        let r = hypot(CGFloat(8.94), CGFloat(5.88))
        left.move(to: CGPoint(x: 100.82, y: 47.66))
        left.addCurve(to: CGPoint(x: 37.6, y: 160),
                      control1: CGPoint(x: 62.1, y: 72.3), control2: CGPoint(x: 37.6, y: 113.8))
        left.addCurve(to: CGPoint(x: 100.82, y: 272.34),
                      control1: CGPoint(x: 37.6, y: 206.2), control2: CGPoint(x: 62.1, y: 247.7))
        left.addArc(center: CGPoint(x: 106.7, y: 263.4), radius: r,
                    startAngle: a, endAngle: a - .pi, clockwise: true)
        left.addCurve(to: CGPoint(x: 65.1, y: 160),
                      control1: CGPoint(x: 82, y: 233.6), control2: CGPoint(x: 65.1, y: 197.8))
        left.addCurve(to: CGPoint(x: 112.58, y: 65.54),
                      control1: CGPoint(x: 65.1, y: 122.2), control2: CGPoint(x: 82, y: 86.4))
        left.addArc(center: CGPoint(x: 106.7, y: 56.6), radius: r,
                    startAngle: .pi - a, endAngle: -a, clockwise: true)
        left.closeSubpath()
        return left
    }()

    static func bracketPair(spread: CGFloat) -> CGPath {
        let pair = CGMutablePath()
        pair.addPath(left, transform: CGAffineTransform(translationX: -spread, y: 0))
        pair.addPath(left, transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 320 + spread, ty: 0))
        return pair
    }

    private static let brackets = bracketPair(spread: 0)

    static func path(in rect: CGRect) -> CGPath {
        let side = min(rect.width, rect.height)
        var transform = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2)
            .scaledBy(x: side / 320, y: side / 320)
        return brackets.copy(using: &transform)!
    }

    static func dot(dark: Bool) -> Color {
        dark ? Color(red: 108 / 255, green: 147 / 255, blue: 1)
             : Color(red: 63 / 255, green: 102 / 255, blue: 1)
    }
}

struct BrandMark: View {
    var ink: Color
    var pulse: CGFloat = 0
    @Environment(\.colorScheme) private var appearance

    private struct Brackets: Shape {
        func path(in rect: CGRect) -> Path { Path(BrandMarkArt.path(in: rect)) }
    }

    var body: some View {
        ZStack {
            Brackets().fill(ink)
            Circle().fill(BrandMarkArt.dot(dark: appearance == .dark))
                .scaleEffect(BrandMarkArt.dotRatio * (1 + 0.25 * pulse))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
