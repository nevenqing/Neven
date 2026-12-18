import AppKit


func rail(_ path: CGPath, _ width: F, _ color: C) {
    let c = flowCtx
    c.addPath(path)
    c.setStrokeColor(color.cgColor)
    c.setLineCap(.round)
    c.setLineWidth(width)
    c.strokePath()
}
func beam(_ path: CGPath, _ width: F, _ a: P, _ b: P, _ colors: [C]) {
    save {
        let stroke = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let g = CGGradient(colorsSpace: flowSpace, colors: colors.map { $0.cgColor } as CFArray, locations: nil)!
        flowCtx.addPath(stroke)
        flowCtx.clip()
        flowCtx.drawLinearGradient(
            g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}

extension R {
    var flowCenter: P { P(x: midX, y: midY) }
}

private func surface(_ r: R, _ corner: F, dark: Bool, accent: C? = nil) {
    save {
        shadow(col(0x252524, dark ? 0.22 : 0.065), 13, 4)
        roundedFill(r, corner, dark ? col(0x252527) : .white)
    }
    let edge = accent?.withAlphaComponent(0.62) ?? (dark ? col(0xffffff, 0.11) : col(0x353533, 0.09))
    roundedFill(r, corner, accent?.withAlphaComponent(0.064) ?? .clear, edge, accent == nil ? 0.8 : 1.3)
}

func flowArt(_ name: String) -> NSImage {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand"),
          let image = NSImage(contentsOf: url) else { return NSImage(size: NSSize(width: 1, height: 1)) }
    return image
}
private let wordmarks = [flowArt("WordLight"), flowArt("WordDark")]
private func show(_ image: NSImage, _ point: P, _ side: F) {
    image.draw(in: center(point, side, side), from: .zero, operation: .sourceOver,
               fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
}

extension FlowFrame {
    private var telling: Bool { intro && time < FlowStory.outro }
    private var reveal: F { intro ? smooth((time - FlowStory.outro) / 0.60) : 1 }
    private var headline: String {
        if telling { return "所思 · 所行 · 所见 · 所历" }
        if !loaded { return "正在读取记录…" }
        if let hover {
            switch hover {
            case .source(let s): return s.name + " · " + num(amount(s)) + " 条"
            case .destination(let d): return d.caption(amount(d))
            }
        }
        if values.entries == 0 && values.days == 0 { return "这段时间还没有记录" }
        return values.summary
    }

    func draw() {
        let l = layout, pal = palette, o = l.hub, u = l.unit
        gradient(R(origin: .zero, size: l.size), 0,
                 dark ? [col(0x171718), col(0x1b1b1d), col(0x171718)] :
                        [col(0xfdfcf9), col(0xf6f5f1), col(0xfdfcf9)], 85)
        bloom(o, 222*u, 222*u, col(dark ? 0x8094cc : 0x96aeff, dark ? 0.08 : 0.115))
        for k:F in [211,293] {
            ellipse(o, k*u, k*u, .clear, pal.fg.withAlphaComponent(dark ? 0.095 : 0.068), 0.7)
        }
        let side = l.markSide
        let clearance = side * BrandMarkArt.clearSpace
        save {
            // Stop the paths and moving packets outside the transparent mark.
            flowCtx.addRect(R(origin: .zero, size: l.size))
            flowCtx.addEllipse(in: center(l.markCenter, clearance, clearance))
            flowCtx.clip(using: .evenOdd)
            for s in FlowSource.allCases {
                route(l.incoming(s), matched: matches(s), count: amount(s), incoming: true, index: s.rawValue)
            }
            for d in FlowDestination.allCases {
                route(l.outgoing(d), matched: matches(d), count: amount(d), incoming: false, index: d.rawValue)
            }
        }
        let pulse: F = reduced ? 0 : scene != nil ? exp(-pow((progress-0.47)*14,2)) :
            (hover != nil ? exp(-pow((highlightTime-0.31)*14,2)) : 0)
        flowCtx.addPath(BrandMarkArt.path(in: center(l.markCenter, side, side)))
        flowCtx.setFillColor(pal.fg.cgColor)
        flowCtx.fillPath()
        let dot = l.markDot
        let size = BrandMarkArt.dotRatio * (1 + 0.25 * pulse) * side
        if pulse > 0.02 {
            bloom(dot,48*u,48*u,col(0x537eff,pulse*0.50))
            ellipse(dot,33*u,33*u,.clear,col(0x7295ff,pulse*0.52),1)
        }
        ellipse(dot, size, size, rgb(C(BrandMarkArt.dot(dark: dark)), col(0xc3d7ff), 0.6 * pulse))
        wordmarks[dark ? 1 : 0].draw(in:center(o.move(0,88*u),95*u,27.23*u),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
        text(headline, o.move(0, 116*u), l.width < 870 ? 12 : 13.5, .medium, pal.sub, mono: true)
        chrome()
        for s in FlowSource.allCases { source(s) }
        for d in FlowDestination.allCases { destination(d) }
        if let current = scene {
            example(current)
        } else if !telling {
            footer()
        }
    }

    private func chrome() {
        let l = layout, p = palette
        surface(l.back, 17, dark: dark)
        symbol("chevron.backward", l.back.flowCenter, 13, p.fg, weight: .semibold)
        text(flowTitle, P(x: l.back.maxX + 13, y: 38), 19, .semibold, p.fg, 0)
        let tabs = l.tabs
        roundedFill(tabs, 17, col(dark ? 0xffffff : 0x353636, dark ? 0.077 : 0.059))
        for i in flowPeriods.indices {
            let box = l.tab(i)
            if period == i {
                save {
                    shadow(col(0x1b1d20, dark ? 0.3 : 0.13), 4, 1)
                    roundedFill(box.insetBy(dx: 2, dy: 3), 14, dark ? col(0x414143) : .white)
                }
            }
            text(flowPeriods[i], box.flowCenter, 13, period == i ? .semibold : .regular, period == i ? p.fg : p.sub)
        }
        for r in [l.theme, l.replay] { surface(r, 17, dark: dark) }
        symbol(dark ? "sun.max" : "moon", l.theme.flowCenter, 14, p.sub)
        let m = l.replay.flowCenter
        symbol(intro ? "forward.end" : "arrow.counterclockwise", m.move(-19, 0), 12, p.sub)
        text(intro ? "跳过" : "重播", m.move(10, 0), 13, .medium, p.sub)
        if intro {
            surface(l.pause, 17, dark: dark)
            symbol(reduced ? "chevron.forward" : paused ? "play.fill" : "pause.fill", l.pause.flowCenter, 12, p.sub)
        }
        text("从哪里来", P(x: l.margin + 12, y: l.top - 14), 12, .semibold, p.muted, 0, tracking: 1.2)
        text("留下了什么", P(x: l.destination(.note).minX + 8, y: l.top - 14), 12, .semibold, p.muted, 0, tracking: 1.2)
        symbol("info.circle", l.info, 15, p.muted)
    }

    private func source(_ s: FlowSource) {
        let l = layout, pal = palette, box = l.source(s)
        let selected = hover == .source(s) || (telling && matches(s))
        let dim = !matches(s) && hover != nil
        if selected {
            surface(box.insetBy(dx: 0, dy: 1), 17, dark: dark, accent: pal.blue)
        }
        drawSourceGlyph(s, active: matches(s) && (hover != nil || telling), dim: dim)
        let x = box.minX + 73 * l.unit
        let point = P(x: x, y: box.midY)
        let names = ["语音录入", "系统分享", "快捷输入", "聊天", "会议和日程"]
        let subtitle = telling ? names[s.rawValue] : loaded ? num(Int((F(amount(s))*reveal).rounded())) + " 条" : "…"
        let fg = dim ? pal.muted : pal.fg
        text(s.name, point.move(0, -10), l.width < 870 ? 14 : 15.5, .semibold, fg, 0)
        text(subtitle, point.move(0, 11), 12.5, .regular, selected ? pal.blue : pal.sub, 0, mono: true)
        if hover == .source(s) { symbol("chevron.right", P(x: box.maxX - 15, y: box.midY), 10, pal.blue) }
    }

    private func destination(_ d: FlowDestination) {
        let box = layout.destination(d), pal = palette
        let selected = matches(d) && (telling || hover != nil)
        let dim = !matches(d) && hover != nil
        let k = min(1.15, box.width / 210)
        let x = box.minX + 39*k, y = box.midY
        save {
            if dim { flowCtx.setAlpha(0.56) }
            surface(box, 19, dark: dark, accent: selected ? pal.blue : nil)
            let bounce = scene?.destination == d && !reduced ? sin(smooth((progress - 0.73)/0.27) * .pi)*0.09 : 0
            show(FlowGlyphs.destination(d, dark: dark, active: selected), P(x: x, y: y), 32 * (k + bounce))
            let line = P(x: x + 37*k, y: y)
            let result = exampleResult(d)
            let expanded: F = result == nil ? 0 : scene == result ? smooth((progress - 0.73)/0.15) : 1
            let gap: F = box.height < 80 ? 19 : 22
            text(d.meaning, line.move(0, -11.5 - expanded*(gap - 11.5)), 16, .semibold, pal.fg, 0)
            let label = telling ? d.name : loaded ? d.caption(Int((F(amount(d))*reveal).rounded())) : d.name + " · …"
            text(label, line.move(0, 12 * (1 - expanded)), 13, .regular, pal.sub, 0, mono: true)
            if let result {
                save {
                    flowCtx.setAlpha(expanded)
                    text(result.result, line.move(0, gap + 3 * (1 - expanded)), 12, .medium, pal.blue, 0)
                }
            }
            if hover == .destination(d) {
                symbol("chevron.right", P(x: box.maxX-16, y: y), 11, pal.blue)
            }
        }
    }

    private func route(_ curve: FlowStream, matched: Bool, count: Int, incoming: Bool, index: Int) {
        let accent = matched && (telling || hover != nil) ? palette.blue : palette.muted
        let end = incoming ? curve.a : curve.d
        let hubColor = palette.blue
        let lit = matched && (telling || hover != nil) && (count > 0 || telling)
        let faint = (!matched && (telling || hover != nil)) || (count == 0 && !telling)
        let strength: F = lit ? 0.94 : faint ? 0.14 : dark ? 0.48 : 0.36
        let colors = incoming ? [accent, hubColor] : [hubColor, accent]
        beam(curve.path(), lit ? 2.15 : 1.15, curve.a, curve.d, colors.map { $0.withAlphaComponent(strength) })
        let marker = accent.withAlphaComponent(lit ? 1 : faint ? 0.26 : 0.75)
        ellipse(end, 8, 8, dark ? col(0x232325) : .white, marker, 1.6)
        guard lit else { return }
        ellipse(end, 4, 4, accent)
        if reduced { return }
        let reverse: Bool
        if case .destination = hover { reverse = true } else { reverse = false }
        let t: F
        if telling {
            let delay: F = scene == .journal && incoming && index == FlowSource.feishu.rawValue ? 0.12 : 0
            t = incoming ? (progress - delay) / (0.46-delay) : (progress - 0.48) / 0.44
        } else {
            let phase = highlightTime / 0.62
            t = incoming != reverse ? phase / 0.5 : (phase - 0.5) / 0.5
        }
        guard (0...1).contains(t) else { return }
        let pos = reverse ? 1-t : t
        let point = curve.at(pos)
        let tail = clamp(pos + (reverse ? 0.26 : -0.26))
        if abs(tail-pos) > 0.01 {
            beam(curve.path(min(pos,tail), max(pos,tail)), 3.1, curve.at(tail), point,
                 [accent.withAlphaComponent(0), accent, .white])
        }
        bloom(point, 21, 21, accent.withAlphaComponent(0.42))
        if let scene {
            let radius = 13 * min(1, sin(t * .pi)*3)
            ellipse(point, radius*2, radius*2, incoming ? accent : rgb(hubColor, accent, t), col(0xffffff, 0.84))
            if radius > 9 {
                let icon = ["waveform", "calendar", "link", "bubble.left.fill"][scene.rawValue]
                if incoming { symbol(icon, point, 11, .white, weight: .semibold) } else { show(FlowGlyphs.packet(scene.destination), point, 14) }
            }
        } else {
            ellipse(point, 8, 8, .white, accent, 2)
        }
    }

    private func footer() {
        let p = palette, y = layout.height - 61
        let hint: String
        if let hover {
            hint = "点按「" + hover.name + "」，查看" + flowPeriods[period] + "的相关记录"
        } else {
            hint = "悬停查看关联，点按两侧查看记录"
        }
        save {
            flowCtx.setAlpha(reveal)
            text("日子里的点滴，慢慢连成了你。", P(x: layout.width/2, y: y), 17, .medium, p.fg, tracking: 0.5)
            text(hint, P(x: layout.width/2, y: y + 28), 12.5, .regular, p.muted)
        }
    }

    private static let journalIcons = [image("Lark.icns"), image("WeChat.icns")]

    private func example(_ scene: FlowStory) {
        let p = palette
        let o = P(x: layout.width/2, y: layout.height-54)
        let box = center(o, 410, 74)
        let t = progress
        surface(box, 19, dark: dark)
        roundedFill(R(x: box.minX+15, y: box.minY+14, width: 39, height: 20), 6, p.blue.withAlphaComponent(0.105))
        text("示例", P(x: box.minX+34, y: o.y-13), 11, .semibold, p.blue)
        for i in FlowStory.allCases.indices {
            let r = R(x: box.minX+16+F(i)*10, y: o.y+12, width: 8, height: 3)
            roundedFill(r, 1.5, i <= scene.rawValue ? p.blue : p.hair)
        }
        let a = P(x: box.minX + 72, y: o.y)
        let b = P(x: box.maxX-18, y: o.y)
        save {
            flowCtx.setAlpha(min(1, 0.55 + min(t,1-t) * 7))
            flowCtx.translateBy(x: 0, y: 4 * (1 - smooth(t*6)))
            if scene == .journal {
                for (i, row) in ["09:30    和团队敲定了新版设计", "18:20    约好周末去看海"].enumerated() {
                    let line = a.move(8, F(i)*24-12)
                    Self.journalIcons[i].draw(in: center(line, 22, 22), from: .zero, operation: .sourceOver,
                                     fraction: 1, respectFlipped: true, hints: nil)
                    text(row, line.move(19,0), 13, .medium, p.fg, 0, mono: true)
                }
                text("同一天", b, 12, .medium, p.sub, 1)
                return
            }
            let subtitle = ["Apple Watch  ·  语音转写", "Mac  ·  识别时间", "iPhone  ·  分享网页"]
            text(subtitle[scene.rawValue], a.move(0, -13), 12, .medium, p.sub, 0)
            let line = a.move(0, 10)
            switch scene {
            case .voice:
                for i in 0..<20 {
                    let h = 4 + (16 + 9 * sin(F(i))) * abs(sin(F(i)*1.7 + t*16))
                    roundedFill(center(b.move(-F(i)*3.5, 0), 2.2, h), 1.1, p.blue)
                }
                let n = Int(ceil(F(scene.example.count)*smooth(t/0.66)))
                text(String(scene.example.prefix(n)), line, 15, .medium, p.fg, 0)
            case .schedule:
                let glow = p.blue.withAlphaComponent(0.14*smooth(t/0.35))
                roundedFill(center(line.move(45, 1), 98, 24), 5, glow)
                text("明天下午三点", line, 15, .medium, p.blue, 0)
                text("和客户开会", line.move(102,0), 15, .medium, p.fg, 0)
                symbol("calendar.badge.clock", b.move(-20,0), 24, p.blue)
            case .article:
                text(scene.example, line, 15, .medium, p.fg, 0)
                let thumb = center(b.move(-27,0), 55, 39)
                gradient(thumb, 7, [col(0x83d2ff), col(0x5d72e8), col(0xa575ed)], 42)
                AIEyeArt.draw(in: flowCtx, rect: center(thumb.flowCenter, 21, 21),
                               ink: C.white.cgColor, blue: C.white.cgColor)
            case .journal: break
            }
        }
    }

}
