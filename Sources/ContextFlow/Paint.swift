import AppKit
import Foundation

typealias F = CGFloat
typealias P = CGPoint
typealias R = CGRect
typealias C = NSColor
func image(_ name: String) -> NSImage {
    if let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "ContextFlow"),
        let result = NSImage(contentsOf: url)
    {
        return result
    }
    let icon = name == "WeChat.icns" ? "bubble.left.and.bubble.right.fill" : "paperplane.fill"
    return NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        ?? NSImage(size: NSSize(width: 80, height: 80))
}
func col(_ v: Int, _ a: F = 1) -> C {
    C(srgbRed: F(v >> 16 & 255) / 255, green: F(v >> 8 & 255) / 255, blue: F(v & 255) / 255, alpha: a)
}
func rgb(_ a: C, _ b: C, _ t: F) -> C { a.blended(withFraction: t, of: b) ?? a }
func clamp(_ t: F) -> F { max(0, min(t, 1)) }
func smooth(_ t: F) -> F {
    let s = clamp(t)
    return s * s * (3 - 2 * s)
}
func center(_ p: P, _ w: F, _ h: F) -> R { R(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h) }
extension P {
    func move(_ x: F, _ y: F) -> P { P(x: self.x + x, y: self.y + y) }
}
var flowCtx: CGContext { NSGraphicsContext.current!.cgContext }
func save(_ actions: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    actions()
    NSGraphicsContext.restoreGraphicsState()
}
func shadow(_ color: C, _ blur: F, _ y: F = 0) {
    flowCtx.setShadow(offset: CGSize(width: 0, height: -y), blur: blur, color: color.cgColor)
}
func roundedFill(_ r: R, _ rad: F, _ c: C, _ stroke: C? = nil, _ width: F = 1) {
    let b = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
    c.setFill()
    b.fill()
    if let stroke {
        stroke.setStroke()
        b.lineWidth = width
        b.stroke()
    }
}
func ellipse(_ p: P, _ w: F, _ h: F, _ color: C, _ stroke: C? = nil, _ width: F = 1) {
    let path = NSBezierPath(ovalIn: center(p, w, h))
    color.setFill()
    path.fill()
    if let stroke {
        stroke.setStroke()
        path.lineWidth = width
        path.stroke()
    }
}
func gradient(_ r: R, _ rad: F, _ colors: [C], _ angle: F = 90) {
    let b = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
    NSGradient(colors: colors)!.draw(in: b, angle: angle)
}
let flowSpace = CGColorSpace(name: CGColorSpace.sRGB)!
func bloom(_ p: P, _ rx: F, _ ry: F, _ c: C) {
    guard rx > 0, ry > 0 else { return }
    save {
        flowCtx.translateBy(x: p.x, y: p.y)
        flowCtx.scaleBy(x: rx, y: ry)
        let g = CGGradient(
            colorsSpace: flowSpace,
            colors: [
                c.cgColor, c.withAlphaComponent(c.alphaComponent * 0.55).cgColor, c.withAlphaComponent(0).cgColor,
            ] as CFArray, locations: [0, 0.38, 1])!
        flowCtx.drawRadialGradient(
            g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
    }
}
func text(
    _ s: String, _ p: P, _ size: F, _ weight: NSFont.Weight, _ c: C, _ align: F = 0.5, mono: Bool = false,
    tracking: F = 0
) {
    let f =
        mono
        ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        : NSFont.systemFont(ofSize: size, weight: weight)
    let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c, .kern: tracking]
    let line = NSAttributedString(string: s, attributes: a)
    let box = line.size()
    line.draw(
        at: P(
            x: (p.x - box.width * align).rounded(.toNearestOrAwayFromZero),
            y: (p.y - box.height / 2).rounded(.toNearestOrAwayFromZero)))
}
func symbol(_ name: String, _ p: P, _ size: F, _ tint: C, weight: NSFont.Weight = .medium) {
    if let glyph = NevenActionIcon.resolve(name) {
        let side = (size * 1.25).rounded()
        let context = flowCtx
        context.saveGState()
        context.translateBy(x: p.x - side / 2, y: p.y - side / 2)
        context.scaleBy(x: side / 24, y: side / 24)
        // Keep cutouts in the icon itself from clearing the diagram underneath.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        glyph.draw(in: context, ink: tint.cgColor)
        context.endTransparencyLayer()
        context.restoreGState()
        return
    }
    guard
        let im = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: size, weight: weight).applying(.init(hierarchicalColor: tint)))
    else { return }
    im.draw(
        in: center(p, im.size.width, im.size.height), from: .zero, operation: .sourceOver, fraction: 1,
        respectFlipped: true, hints: nil)
}
func artwork(_ w: Int, _ h: Int, _ content: () -> Void) -> NSImage {
    let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: flowSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(cgContext: c, flipped: true)
    NSGraphicsContext.current = gc
    c.translateBy(x: 0, y: F(h))
    c.scaleBy(x: 1, y: -1)
    content()
    NSGraphicsContext.restoreGraphicsState()
    return NSImage(cgImage: c.makeImage()!, size: NSSize(width: w, height: h))
}
