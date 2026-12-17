import AppKit

/// Cache the module masks in the colors used by the flow. The animation only draws images.
enum FlowGlyphs {
    static let wechat = image("WeChat.icns")
    static let feishu = image("Lark.icns")

    private static func modules(_ color: C, selected: Bool) -> [FlowDestination: NSImage] {
        Dictionary(uniqueKeysWithValues: FlowDestination.allCases.map { destination in
            let mask = flowArt(destination.module.asset(selected: selected))
            let tinted = artwork(144, 144) {
                let rect = R(x: 0, y: 0, width: 144, height: 144)
                mask.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                color.setFill()
                rect.fill(using: .sourceAtop)
            }
            return (destination, tinted)
        })
    }

    private static let normal = [false, true].map { modules(FlowPalette(dark: $0).sub, selected: false) }
    private static let focused = [false, true].map { modules(FlowPalette(dark: $0).blue, selected: true) }
    private static let packets = modules(.white, selected: true)

    static func destination(_ d: FlowDestination, dark: Bool, active: Bool) -> NSImage {
        (active ? focused : normal)[dark ? 1 : 0][d]!
    }

    static func packet(_ d: FlowDestination) -> NSImage { packets[d]! }
}

extension FlowFrame {
    func drawSourceGlyph(_ source: FlowSource, active: Bool, dim: Bool) {
        let lift: F = reduced || !active ? 0 : scene != nil ? sin(progress * .pi) : focus
        let point = layout.model(source).move(0, -3 * lift)
        let side = 32 * layout.unit * (1 + lift * 0.09)
        save {
            if dim { flowCtx.setAlpha(0.44) }
            switch source.glyph {
            case .device(let device):
                let ctx = flowCtx
                ctx.translateBy(x: point.x, y: point.y)
                ctx.scaleBy(x: side / 24, y: side / 24)
                ctx.translateBy(x: -12, y: -12)
                ctx.setLineJoin(.round)
                rail(device.outline, FlowDevice.stroke, active ? palette.blue : palette.sub)
                if source == .watch && scene == .voice && !reduced {
                    ctx.translateBy(x: 0, y: 12)
                    ctx.scaleBy(x: 1, y: 0.83 + 0.25 * sin(time * 18))
                    ctx.translateBy(x: 0, y: -12)
                }
                rail(device.detail, FlowDevice.stroke, palette.blue)
            case .wechat, .feishu:
                let logo = source == .wechat ? FlowGlyphs.wechat : FlowGlyphs.feishu
                logo.draw(in: center(point, side, side), from: .zero, operation: .sourceOver,
                          fraction: active ? 1 : 0.82, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            }
        }
    }
}
