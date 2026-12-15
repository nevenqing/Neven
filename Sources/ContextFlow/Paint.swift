import AppKit
import Foundation
import SceneKit

typealias F = CGFloat
typealias P = CGPoint
typealias R = CGRect
typealias C = NSColor
let flowPi = F.pi
func image(_ name: String) -> NSImage {
    let directory = name == "AppMark.png" ? nil : "ContextFlow"
    if let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: directory),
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
func wallpaper(_ w: F, _ h: F, _ rad: F) {
    save {
        let full = R(x: 0, y: 0, width: w, height: h)
        NSBezierPath(roundedRect: full, xRadius: rad, yRadius: rad).addClip()
        gradient(full, 0, [col(0x2048be), col(0x5298f8), col(0xbeeaff)], 58)
        bloom(P(x: w * 0.86, y: h * 0.08), w * 0.78, h * 0.86, col(0xe0fcff))
        for i in 0..<3 {
            let b = NSBezierPath()
            let offset = F(i) * h * 0.165
            b.move(to: P(x: 0, y: h * 0.76 + offset))
            b.curve(
                to: P(x: w, y: h * 0.16 + offset), controlPoint1: P(x: w * 0.31, y: h * 0.32 + offset),
                controlPoint2: P(x: w * 0.68, y: h * 0.78 + offset))
            b.line(to: P(x: w, y: h * 1.7))
            b.line(to: P(x: 0, y: h * 1.7))
            b.close()
            let set = [
                [0xd6faff, 0x329cf9, 0x2055eb], [0x65bdff, 0x3247bb, 0x202968], [0x202868, 0x92baff, 0xcedfff],
            ][i]
            NSGradient(colors: set.map { col($0) })!.draw(in: b, angle: i == 1 ? 31 : 112)
        }
    }
}
func phoneFace(_ step: Int) -> NSImage {
    artwork(480, 996) {
        wallpaper(480, 996, 66)
        roundedFill(R(x: 171, y: 16, width: 138, height: 40), 20, col(0x030509))
        text("9:41", P(x: 81, y: 40), 24, .semibold, col(0x142856))
        roundedFill(R(x: 375, y: 31, width: 39, height: 17), 6, col(0x173469))
        let card = R(x: 28, y: 198, width: 424, height: 382)
        save {
            shadow(col(0x163cad, 0.25), 25, 10)
            roundedFill(card, 32, col(0xffffff, 0.96))
        }
        text("笔记", P(x: 66, y: 256), 47, .bold, col(0x0a2340), 0)
        for j in 0..<3 {
            let n = min(max(step - j * 3, 0), 3)
            let width = F(n) * [104, 88, 63][j]
            if n > 0 { roundedFill(R(x: 70, y: 329 + F(j) * 64, width: width, height: 17), 8, col(0x476485, 0.7)) }
            if n != 3 && step >= j * 3 {
                roundedFill(R(x: 78 + width, y: 312 + F(j) * 64, width: 7, height: 51), 3, col(0x3579ff))
            }
        }
        roundedFill(R(x: 0, y: 662, width: 480, height: 334), 26, col(0xdbe6f4, 0.94))
        for j in 0...2 {
            for k in 0..<10 - j {
                let active = step % 3 == j && (step * 7) % 7 + j * 2 + 2 == k
                roundedFill(
                    R(x: 10 + F(j) * 23 + F(k) * 46, y: 696 + F(j) * 62, width: 38, height: 50), 7,
                    active ? col(0x327fff) : .white)
            }
        }
        roundedFill(R(x: 118, y: 882, width: 244, height: 53), 8, .white)
        roundedFill(R(x: 164, y: 965, width: 152, height: 7), 4, col(0x1d3149))
    }
}
func macFace(_ step: Int) -> NSImage {
    artwork(1000, 632) {
        wallpaper(1000, 632, 30)
        roundedFill(R(x: 425, y: -9, width: 150, height: 37), 10, col(0x080a0e))
        save {
            shadow(col(0x152258, 0.38), 48, 22)
            roundedFill(R(x: 138, y: 134, width: 724, height: 356), 31, col(0xffffff, 0.96))
        }
        for i in 0..<3 { ellipse(P(x: 178 + F(i) * 31, y: 168), 20, 20, col([0xff6e65, 0xfbc74a, 0x41ce70][i])) }
        roundedFill(R(x: 185, y: 230, width: 622, height: 126), 18, col(0xeaf0f9))
        roundedFill(R(x: 214, y: 275, width: F(70 + step * 52), height: 22), 10, col(0x486387))
        roundedFill(R(x: 300 + F(step * 52), y: 253, width: 5, height: 66), 2, col(0x3888ff))
        roundedFill(R(x: 662, y: 383, width: 143, height: 68), 19, col(0x247bff))
        text("保存", P(x: 734, y: 415), 39, .medium, .white)
        for i in 0...6 {
            roundedFill(
                R(x: 362 + F(i) * 41, y: 568, width: 34, height: 34), 9,
                col([0xffffff, 0xe78aff, 0x289bff, 0x03dcb6, 0xffffff, 0xffb64c, 0xf9fbff][i]))
        }
    }
}
func watchFace(_ phase: Int) -> NSImage {
    artwork(440, 524) {
        gradient(R(x: 0, y: 0, width: 440, height: 524), 104, [col(0x282e3e), col(0x080b11), col(0x020309)], 54)
        if phase == 18 {
            ellipse(P(x: 220, y: 256), 292, 292, col(0x243958))
            symbol("waveform", P(x: 220, y: 256), 154, col(0x92c4ff), weight: .semibold)
            return
        }
        ellipse(P(x: 89, y: 74), 24, 24, col(0xff563d))
        text("9:41", P(x: 331, y: 76), 44, .semibold, col(0xffffff))
        for k in -10...10 {
            let v = F(k + 10)
            let d = (1 - abs(F(k) / 11))
            let buzz = abs(sin(v * 31.7 + 0.8 + F(phase) * flowPi / 9))
            let height = 18 + 174 * d * (0.20 + buzz * 0.80)
            let color = rgb(col(0xff4a35), col(0xffac58), abs(F(k) / 10) * 0.91)
            roundedFill(center(P(x: 220 + F(k) * 17, y: 226), 11, height), 5.5, color)
        }
        text("语音笔记", P(x: 220, y: 365), 40, .medium, .white)
        ellipse(P(x: 220, y: 450), 78, 78, col(0xff5344))
        roundedFill(center(P(x: 220, y: 450), 32, 32), 7, .white)
    }
}
func deskMap() -> NSImage {
    artwork(1024, 512) {
        gradient(
            R(x: 0, y: 0, width: 1024, height: 512), 0,
            [col(0xffffff), col(0xb4c5e2), col(0xf3f5ff), col(0x242a3d), col(0x8796b9), col(0xd7eaff)], 90)
        for a in [20, 372, 900] { roundedFill(R(x: a, y: 80, width: 95, height: 270), 8, .white) }
        roundedFill(R(x: 570, y: 60, width: 135, height: 347), 12, col(0x313858))
    }
}
