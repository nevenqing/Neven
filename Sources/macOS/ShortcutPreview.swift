import SwiftUI

/// One clock drives both the keyboard and the miniature, including the time
/// needed to select text or copy something *before* using the shortcut.
struct ShortcutFrame {
    let action: NativeShortcutAction
    let elapsed: Double
    var video = false
    var resting = false

    var trigger: Double {
        switch action {
        case .quick, .snip: 0.42
        case .clipboard: 1.64
        case .selection: 1.05
        }
    }

    var duration: Double {
        switch action {
        case .quick, .snip: trigger + 3.25
        case .selection: trigger + 2.28
        case .clipboard: trigger + 2.64
        }
    }
    var time: Double { elapsed - trigger }

    static func still(_ action: NativeShortcutAction) -> Self {
        let frame = Self(action: action, elapsed: 0)
        let offset: Double = switch action {
        case .quick: 2.18
        case .clipboard: 1.1
        case .selection: 2
        case .snip: 2.45
        }
        return Self(action: action, elapsed: frame.trigger + offset, resting: true)
    }

    func ease(_ start: Double, _ duration: Double) -> Double {
        let p = min(1, max(0, (time - start) / duration))
        return p * p * (3 - 2 * p)
    }

    // The last key lands on the trigger. Hold modifiers a little longer.
    func depth(at index: Int, count: Int) -> Double {
        let lead = Double(count - index - 1) * 0.068
        return ease(-lead - 0.09, 0.09) - ease(0.25 + lead * 0.6, 0.15)
    }
}

/// Pure illustration. Never samples the real desktop, pasteboard or selection.
struct ShortcutPreview: View {
    let frame: ShortcutFrame
    private var t: Double { frame.time }
    private let accent = SuishouTheme.accent
    private let paper = SuishouTheme.panel
    private let ink = SuishouTheme.ink

    var body: some View {
        ZStack {
            switch frame.action {
            case .quick: quick
            case .clipboard: clipboard
            case .selection: selection
            case .snip: snip
            }
        }
        .frame(width: 144, height: 68)
        .foregroundStyle(ink)
        .font(.system(size: 9, weight: .medium))
        .lineLimit(1)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ink.opacity(0.09)) }
        .accessibilityHidden(true)
    }

    private func panel(_ w: CGFloat, _ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(paper)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(ink.opacity(0.09), lineWidth: 0.6) }
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1.5)
            .frame(width: w, height: h)
    }

    private func cursor(_ x: CGFloat, _ y: CGFloat, tap: Double = 0) -> some View {
        NevenActionIcon.drag.image(13)
            .foregroundStyle(ink)
            .shadow(color: paper, radius: 0.8)
            .scaleEffect(1 - tap * 0.2, anchor: .topLeading)
            .position(x: x, y: y)
    }

    private func caret(_ x: CGFloat, _ y: CGFloat) -> some View {
        Capsule().fill(accent).frame(width: 1.2, height: 11).position(x: x, y: y)
    }

    private func save(_ title: String, enabled: Bool) -> some View {
        Text(title).font(.system(size: 8, weight: .medium))
            .foregroundStyle(.white).padding(.horizontal, 5).frame(height: 13)
            .background(Color(red: 0.26, green: 0.39, blue: 0.92).opacity(enabled ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 4))
    }

    private var quick: some View {
        let show = frame.ease(0, 0.28)
        let task = frame.ease(0.63, 0.24)
        let text = "周五和客户确认方案"
        let length = Int(frame.ease(0.86, 1.25) * Double(text.count))
        let saved = frame.ease(2.52, 0.2)
        let tap = frame.ease(2.38, 0.12) - frame.ease(2.50, 0.14)
        return ZStack {
            DesktopLandscape()
            ZStack {
                panel(124, 56)
                Capsule().fill(ink.opacity(0.08)).frame(width: 112, height: 14).position(x: 72, y: 18)
                Capsule().fill(paper).frame(width: 36, height: 12)
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                    .position(x: 35 + 37 * task, y: 18)
                HStack(spacing: 0) {
                    ForEach(["笔记", "任务", "收藏"], id: \.self) { title in
                        Text(title).frame(width: 37)
                    }
                }.font(.system(size: 8, weight: .medium)).position(x: 72, y: 18)
                (Text(String(text.prefix(min(length, 2)))).foregroundColor(length >= 2 ? accent : ink)
                 + Text(String(text.prefix(length).dropFirst(2))))
                    .fixedSize().frame(width: 108, alignment: .leading).position(x: 72, y: 35)
                caret(18.5 + 9 * Double(length), 35).opacity(1 - saved)
                if length >= 2 {
                    HStack(spacing: 2) {
                        NevenActionIcon.calendar.image(9)
                        Text("周五").font(.system(size: 8))
                    }.foregroundStyle(accent).position(x: 31, y: 51)
                }
                save("保存", enabled: length > 0).scaleEffect(1 - 0.09 * tap).position(x: 113, y: 51)
                cursor(79 + 39 * frame.ease(1.85, 0.48), 23 + 32 * frame.ease(1.85, 0.48), tap: tap)
                    .opacity(frame.resting ? 0 : frame.ease(0.3, 0.22))
            }
            .opacity(show * (1 - saved))
            .scaleEffect(0.84 + 0.16 * show - 0.07 * saved)
            .offset(y: 9 * (1 - show) - 6 * saved)
            HStack(spacing: 4) {
                NevenActionIcon.done.image(12).foregroundStyle(.green)
                Text("已存为任务")
            }.padding(7).background(paper, in: Capsule()).shadow(radius: 3)
                .opacity(saved).offset(y: 5 * (1 - saved))
        }
    }

    private var clipboard: some View {
        let show = frame.ease(0, 0.32) - frame.ease(1.42, 0.26)
        let select = frame.ease(0.58, 0.33)
        let paste = frame.ease(1.54, 0.28)
        let copiedImage = frame.ease(-0.91, 0.18)
        return ZStack {
            LinearGradient(colors: [.mint.opacity(0.32), .cyan.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
            panel(126, 55)
            HStack(spacing: 4) {
                NevenActionIcon.copy.image(10).foregroundStyle(accent)
                Text("周五见").opacity(1 - copiedImage)
                DesktopLandscape().frame(width: 26, height: 15).clipShape(RoundedRectangle(cornerRadius: 3))
                    .offset(x: -30).opacity(copiedImage)
            }.position(x: 79, y: 21).opacity(1 - frame.ease(-0.41, 0.2))
            RoundedRectangle(cornerRadius: 4).fill(ink.opacity(0.06)).frame(width: 110, height: 17)
                .position(x: 72, y: 44 - 23 * show)
            Text("周五见").position(x: 36, y: 44 - 23 * show).opacity(paste)
            caret(22 + 29 * paste, 44 - 23 * show)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.14)).frame(width: 136, height: 37)
                HStack(spacing: 5) {
                    DesktopLandscape().frame(width: 38, height: 24).clipShape(RoundedRectangle(cornerRadius: 3))
                    Text("周五见").foregroundStyle(.white).frame(width: 40, height: 24)
                        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
                    NevenActionIcon.link.image(13).foregroundStyle(.white.opacity(0.8)).frame(width: 38, height: 24)
                        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
                }
                RoundedRectangle(cornerRadius: 5).strokeBorder(.blue, lineWidth: 1.6)
                    .frame(width: 44, height: 28).offset(x: -44 * (1 - select))
                cursor(39 + 45 * select, 26, tap: frame.ease(1.23, 0.12) - frame.ease(1.35, 0.13))
                    .opacity(frame.resting ? 0 : 1)
            }.frame(width: 136, height: 37).position(x: 72, y: 49 + 39 * (1 - show))
        }
    }

    private var selection: some View {
        let highlighted = frame.ease(-0.96, 0.56)
        let show = frame.ease(0, 0.38)
        let travel = frame.ease(0.06, 0.5)
        return ZStack {
            LinearGradient(colors: [.purple.opacity(0.25), .indigo.opacity(0.16)], startPoint: .top, endPoint: .bottomTrailing)
            panel(124, 72).offset(y: 10)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(ink.opacity(0.16)).frame(width: 84, height: 3)
                Capsule().fill(ink.opacity(0.10)).frame(width: 106, height: 3)
                Color.clear.frame(height: 11)
                Capsule().fill(ink.opacity(0.12)).frame(width: 90, height: 3)
                Capsule().fill(ink.opacity(0.10)).frame(width: 100, height: 3)
            }.frame(width: 106).position(x: 72, y: 40 - 2 * show)
            Color.blue.opacity(0.26).frame(width: 74 * highlighted, height: 13)
                .position(x: 18 + 37 * highlighted, y: 40 - 2 * show)
            cursor(20 + 74 * highlighted, 45).opacity(1 - show)
            ZStack {
                panel(115, 53)
                HStack(spacing: 3) {
                    NevenModule.note.glyph(10)
                    Text("笔记").font(.system(size: 8))
                }.foregroundStyle(accent).position(x: 35, y: 16)
                Text("来自网页").font(.system(size: 7.5)).foregroundStyle(.secondary).position(x: 39, y: 47)
                save("确认保存", enabled: travel == 1).position(x: 101, y: 47)
            }.opacity(show).offset(x: 17 - 12 * show, y: 16 - 17 * show)
            Text("在灵感出现时记录").position(x: 55 + 7 * travel, y: 40 - 10 * travel)
            caret(100, 30).opacity(travel - frame.ease(1.02, 0.08) + frame.ease(1.40, 0.08))
        }
    }

    private var snip: some View {
        let show = frame.ease(0, 0.2)
        let drag = frame.ease(0.29, 0.82)
        let region = CGRect(x: 22, y: 9, width: 100 * drag, height: 38 * drag)
        let mark = frame.ease(1.3, 0.65)
        let tray = frame.ease(frame.video ? 1.23 : 1.94, 0.25)
        return ZStack {
            DesktopLandscape(sunset: true)
            Path { path in
                path.addRect(CGRect(x: 0, y: 0, width: 144, height: 68))
                path.addRect(region)
            }.fill(.black.opacity(0.48 * show), style: FillStyle(eoFill: true))
            Path(region).stroke(.white, lineWidth: 1).opacity(show)
            NevenActionIcon.add.image(13).foregroundStyle(.white)
                .shadow(radius: 1).position(x: region.maxX, y: region.maxY).opacity(show * (1 - mark))
            if frame.video {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 6, height: 6)
                    Text(t < 2.36 ? "00:00" : "00:01").monospacedDigit()
                    NevenActionIcon.stop.image(9)
                }.foregroundStyle(.white).padding(.horizontal, 6).frame(height: 15)
                    .background(.black.opacity(0.76), in: Capsule()).opacity(tray).position(x: 86, y: 57)
            } else {
                Ellipse().trim(from: 0, to: mark).stroke(.red, style: .init(lineWidth: 1.8, lineCap: .round))
                    .frame(width: 27, height: 22).position(x: 99, y: 23)
                HStack(spacing: 9) {
                    ForEach([NevenModule.task, .bookmark, .note], id: \.rawValue) { $0.glyph(11) }
                }
                .padding(.horizontal, 7).frame(height: 16).background(paper, in: Capsule())
                .opacity(tray).position(x: 90, y: 57 + 6 * (1 - tray))
            }
        }
    }
}

private struct DesktopLandscape: View {
    var sunset = false

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 144, y: size.height / 68)
            let sky: [Color] = sunset ? [Color(red: 0.45, green: 0.6, blue: 0.92), .orange.opacity(0.75)]
                                       : [Color(red: 0.36, green: 0.56, blue: 0.97), .cyan.opacity(0.52)]
            context.fill(Path(CGRect(x: 0, y: 0, width: 144, height: 68)),
                         with: .linearGradient(Gradient(colors: sky), startPoint: .zero, endPoint: .init(x: 16, y: 52)))
            context.fill(Path(ellipseIn: CGRect(x: 92, y: 16, width: 14, height: 14)), with: .color(.white.opacity(0.9)))
            for i in 0...2 {
                let y = CGFloat(i) * 8
                var hills = Path()
                hills.move(to: CGPoint(x: 0, y: 37 + y))
                hills.addCurve(to: CGPoint(x: 144, y: 23 + y * 2),
                               control1: CGPoint(x: 52, y: CGFloat(i) * 32),
                               control2: CGPoint(x: 72, y: 85 - y * 3))
                hills.addLine(to: CGPoint(x: 144, y: 68))
                hills.addLine(to: CGPoint(x: 0, y: 68))
                hills.closeSubpath()
                context.fill(hills, with: .color(Color(red: 0.1, green: 0.28, blue: 0.64).opacity(0.34 + 0.16 * Double(i))))
            }
        }
    }
}
