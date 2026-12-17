import CoreGraphics

extension FlowDestination {
    var module: NevenModule {
        switch self {
        case .note: .note
        case .task: .task
        case .bookmark: .bookmark
        case .diary: .diary
        }
    }
}

extension FlowSource {
    enum Glyph {
        case device(FlowDevice)
        case wechat, feishu
    }

    var glyph: Glyph {
        switch self {
        case .watch: .device(.watch)
        case .phone: .device(.phone)
        case .mac: .device(.mac)
        case .wechat: .wechat
        case .feishu: .feishu
        }
    }
}

/// Shared vector artwork. Both canvases use the same optical center and stroke width.
struct FlowDevice {
    let outline: CGPath
    let detail: CGPath
    static let stroke: CGFloat = 1.85

    private static func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius)
        return path
    }

    static let watch: Self = {
        let body = frame(5, 5, 13.5, 14, 4)
        body.move(to: .init(x: 20.5, y: 9))
        body.addLine(to: .init(x: 20.5, y: 11.5))
        for y in [2.0, 22.0] {
            body.move(to: .init(x: 8.5, y: y))
            body.addLine(to: .init(x: 15, y: y))
        }
        let wave = CGMutablePath()
        for (index, height) in [1.0, 3.0, 1.6].enumerated() {
            let x = 8.5 + Double(index) * 3.25
            wave.move(to: .init(x: x, y: 12 - height))
            wave.addLine(to: .init(x: x, y: 12 + height))
        }
        return Self(outline: body, detail: wave)
    }()

    static let phone: Self = {
        let body = frame(5.5, 2, 13, 20, 3.5)
        body.move(to: .init(x: 10, y: 18.8))
        body.addLine(to: .init(x: 14, y: 18.8))
        let island = CGMutablePath()
        island.move(to: .init(x: 10.5, y: 5.2))
        island.addLine(to: .init(x: 13.5, y: 5.2))
        return Self(outline: body, detail: island)
    }()

    static let mac: Self = {
        let body = frame(3.5, 4.5, 17, 12.8, 2.3)
        body.move(to: .init(x: 1.5, y: 17.3))
        body.addLine(to: .init(x: 22.5, y: 17.3))
        let base = CGMutablePath()
        base.move(to: .init(x: 4, y: 20.5))
        base.addLine(to: .init(x: 20, y: 20.5))
        return Self(outline: body, detail: base)
    }()
}
