import SwiftUI

/// An illustration only. Playback has no access to the pasteboard, Photos or the capture store.
struct BackTapPreview: View {
    let gesture: BackTapGesture
    let swapped: Bool
    let entering: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var start: Date?
    @State private var finished = false

    private var count: Int { gesture == .double ? 2 : 3 }
    private var destination: String { gesture.label(swapped: swapped) }
    private var module: NevenModule { gesture.destination(swapped: swapped) == .collection ? .bookmark : .task }

    var body: some View {
        Group {
            if reduceMotion || finished {
                frame(4)
            } else if let start {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: scene != .active)) { context in
                    frame(context.date.timeIntervalSince(start))
                }
            } else {
                frame(0)
            }
        }
        .task(id: reduceMotion) {
            guard !reduceMotion, !finished else { return }
            do {
                // Let the settings page settle before the first impact. Replays
                // and changes to the destination have no navigation transition.
                if entering { try await Task.sleep(for: .milliseconds(600)) }
                start = Date()
                try await Task.sleep(for: .milliseconds(2450))
                finished = true
            } catch { return }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 168)
        .background(LinearGradient(colors: [PhonePalette.selection, PhonePalette.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("演示，\(gesture.title) iPhone 背面，将截图或复制内容存入\(destination)")
    }

    private func frame(_ time: Double) -> some View {
        let beat = Beat(time: time, count: count)
        return GeometryReader { proxy in
            let width = proxy.size.width
            let scale = min(width / 298, 1)
            let phoneX = width * 0.24
            let cardX = width * 0.70
            let cardWidth = min(width * 0.50, 170)
            ZStack {
                handAndPhone(beat)
                    .scaleEffect(scale, anchor: .bottom)
                    .position(x: phoneX, y: 84)
                VStack(spacing: 14) {
                    HStack(spacing: 7) {
                        Text(gesture.title).foregroundStyle(PhonePalette.ink)
                        NevenActionIcon.forward.image(13).foregroundStyle(PhonePalette.icon)
                        Text(destination).foregroundStyle(PhonePalette.accent)
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.76)
                    example(beat)
                }
                .frame(width: cardWidth)
                .position(x: cardX, y: 84)
                if beat.transfer > 0 && beat.transfer < 1 {
                    let progress = beat.transfer
                    let origin = phoneX + 3 * scale
                    let target = cardX - cardWidth / 2 + 24
                    let arc = sin(.pi * progress)
                    NevenActionIcon.copy.image(16).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(PhonePalette.action, in: RoundedRectangle(cornerRadius: 9))
                        .shadow(color: PhonePalette.action.opacity(0.24), radius: 4, y: 3)
                        .scaleEffect(0.7 + 0.4 * arc)
                        .opacity(min(1, arc * 2.8))
                        .position(x: origin + (target - origin) * progress,
                                  y: 168 - 59 * scale - 28 * arc - 6 * progress)
                }
            }
        }
    }

    private func example(_ beat: Beat) -> some View {
        let ready = beat.settle
        return HStack(spacing: 8) {
            ZStack {
                NevenActionIcon.copy.image(19)
                    .foregroundStyle(PhonePalette.secondaryText)
                    .opacity(1 - ready).scaleEffect(1 - ready * 0.35)
                module.glyph(21, selected: true)
                    .foregroundStyle(PhonePalette.accent)
                    .opacity(ready).scaleEffect(0.6 + ready * 0.4 + beat.landing * 0.14)
            }
            .frame(width: 28, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                ZStack(alignment: .leading) {
                    Text("复制内容示例").foregroundStyle(PhonePalette.secondaryText).opacity(1 - ready)
                    Text("示例 · 存入" + destination).foregroundStyle(PhonePalette.accent).opacity(ready)
                }.font(.system(size: 11, weight: .medium))
                Text("周六去看展").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(PhonePalette.ink)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(PhonePalette.accent.opacity(0.09 + beat.landing * 0.35))
        }
        .shadow(color: Color.black.opacity(0.07), radius: 7, y: 3)
        .scaleEffect(1 + beat.landing * 0.035)
    }

    private func handAndPhone(_ beat: Beat) -> some View {
        ZStack {
            PreviewHandset()
                .rotationEffect(.degrees(-7 + beat.press * 1.2))
                .scaleEffect(1 - beat.press * 0.015)
                .position(x: 64, y: 129 + beat.press * 1.2)
            ZStack {
                Circle().fill(PhonePalette.accent.opacity(0.09 + 0.13 * beat.press)).frame(width: 34)
                ForEach(0..<count, id: \.self) { n in
                    let ripple = beat.ripple(n)
                    Circle().strokeBorder(PhonePalette.accent, lineWidth: 2 - ripple)
                        .frame(width: 16 + 66 * ripple)
                        .opacity(ripple > 0 ? (1 - ripple) * 0.84 : 0)
                }
                NevenActionIcon.tap.image(40)
                    .foregroundStyle(PhonePalette.accent)
                    .shadow(color: PhonePalette.surface.opacity(0.95), radius: 1)
                    .rotationEffect(.degrees(-17))
                    .scaleEffect(1 - 0.13 * beat.press)
                    .offset(x: 9 + 4 * (1 - beat.press), y: 6 + 5 * (1 - beat.press))
            }
            .position(x: 63, y: 109)
            HStack(spacing: 5) {
                ForEach(0..<count, id: \.self) { n in
                    Circle().fill(PhonePalette.accent.opacity(beat.struck(n) ? 1 : 0.19))
                        .frame(width: 6, height: 6).scaleEffect(1 + 0.35 * beat.press(at: n))
                }
            }.position(x: 67, y: 149)
        }.frame(width: 120, height: 168)
    }

    /// The fingertip, impact rings, count and transfer share one clock.
    private struct Beat {
        let time: Double
        let count: Int
        private func delta(_ n: Int) -> Double { time - (0.52 + 0.4 * Double(n)) }
        private var sinceLast: Double { delta(count - 1) }
        func struck(_ n: Int) -> Bool { delta(n) >= 0 }
        func press(at n: Int) -> Double { smooth(1 - abs(delta(n)) / 0.17) }
        var press: Double { (0..<count).map { press(at: $0) }.max() ?? 0 }
        func ripple(_ n: Int) -> Double { min(1, max(0, delta(n) / 0.6)) }
        var transfer: Double { smooth((sinceLast - 0.16) / 0.53) }
        var settle: Double { smooth((sinceLast - 0.55) / 0.24) }
        var landing: Double { smooth(1 - abs(sinceLast - 0.79) / 0.24) }

        private func smooth(_ value: Double) -> Double {
            let p = min(1, max(0, value))
            return p * p * (3 - 2 * p)
        }
    }
}

private struct PreviewHandset: View {
    private var shell: some ShapeStyle {
        LinearGradient(colors: [PhonePalette.surface, PhonePalette.selection, PhonePalette.surface],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 23, style: .continuous)
        ZStack(alignment: .topLeading) {
            outline.fill(PhonePalette.icon.opacity(0.28))
                .overlay(outline.strokeBorder(PhonePalette.icon.opacity(0.45), lineWidth: 0.7))
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .fill(shell).padding(2)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(shell)
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 1)
                lens.position(x: 13, y: 13)
                lens.position(x: 13, y: 34)
                lens.position(x: 33, y: 23.5)
                Circle().fill(Color(white: 0.99)).frame(width: 7)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12)))
                    .position(x: 32, y: 8)
                Circle().fill(Color(white: 0.16)).frame(width: 7).position(x: 32, y: 39)
            }.frame(width: 47, height: 47).padding(8)
        }
        .frame(width: 102, height: 209)
        .shadow(color: Color.black.opacity(0.13), radius: 8, x: 1, y: 4)
    }

    private var lens: some View {
        ZStack {
            Circle().fill(Color(white: 0.13))
                .overlay(Circle().strokeBorder(PhonePalette.icon.opacity(0.86), lineWidth: 1.4))
            Circle().fill(Color(white: 0.045)).frame(width: 11)
            Circle().fill(PhonePalette.action.opacity(0.28)).frame(width: 6)
            Circle().fill(.white.opacity(0.45)).frame(width: 2).offset(x: -2, y: -2)
        }.frame(width: 19, height: 19)
    }
}
