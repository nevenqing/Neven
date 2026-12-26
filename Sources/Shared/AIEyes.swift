import SwiftUI

/// Motion in the same coordinate space as the brand mark. The brackets never move.
struct AIEyePose: Equatable {
    var gaze: CGPoint = .zero
    var openness: CGFloat = 1

    static func orbit(_ elapsed: TimeInterval) -> Self {
        let angle = elapsed * 2 * .pi / 1.48
        let distance = min(1, max(0, elapsed / 0.18))
        return .init(gaze: CGPoint(x: 15 * sin(angle) * distance, y: -12 * cos(angle) * distance))
    }

    static func blink(_ elapsed: TimeInterval) -> Self {
        // Leave a beat for a fast local result to appear during sheet presentation.
        let t = elapsed - 0.14
        guard t > 0, t < 0.28 else { return .init() }
        let amount = t < 0.105 ? t / 0.105 : (0.28 - t) / 0.175
        return .init(openness: 1 - 0.83 * amount * amount * (3 - 2 * amount))
    }
}

enum AIEyeArt {
    static func brackets(_ side: CGFloat) -> CGPath {
        BrandMarkArt.path(in: CGRect(x: -side * 0.055, y: -side * 0.055, width: side * 1.11, height: side * 1.11))
    }

    static func eyes(_ side: CGFloat, pose: AIEyePose = .init()) -> CGPath {
        let unit = side / 282
        let radiusY = 26 * pose.openness
        let path = CGMutablePath()
        for x: CGFloat in [122, 198] {
            path.addEllipse(in: CGRect(x: (x - 19 - 21 + pose.gaze.x) * unit,
                                       y: (153 - 19 - radiusY + pose.gaze.y) * unit,
                                       width: 42 * unit, height: 2 * radiusY * unit))
        }
        return path
    }

    /// A single foreground mask keeps both the eyes and outline legible on
    /// selected settings rows, colored tiles and high-contrast backgrounds.
    static func template(_ size: CGFloat) -> some View {
        ZStack {
            Path(brackets(size)).fill(.foreground).stroke(.foreground, lineWidth: size / 141)
            Path(eyes(size)).fill(.foreground)
        }.frame(width: size, height: size).accessibilityHidden(true)
    }

    // Native menu images and the AppKit illustration share the SwiftUI geometry.
    static func draw(in context: CGContext, rect: CGRect, ink: CGColor, blue: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        let side = min(rect.width, rect.height)
        context.translateBy(x: rect.midX - side / 2, y: rect.midY - side / 2)
        context.addPath(brackets(side))
        context.setLineWidth(side / 141)
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        context.drawPath(using: .fillStroke)
        context.addPath(eyes(side))
        context.setFillColor(blue)
        context.fillPath()
    }
}

/// Static artwork is also suitable for WidgetKit and non-interactive surfaces.
struct AIEyeGlyph: View, Animatable {
    let size: CGFloat
    var pose = AIEyePose()
    var reversed = false
    var pupilOffset: CGSize = .zero
    @Environment(\.colorScheme) private var scheme

    // Translate the path itself so a sub-point gaze isn't rounded to whole pixels.
    var animatableData: CGSize.AnimatableData {
        get { pupilOffset.animatableData }
        set { pupilOffset.animatableData = newValue }
    }

    var body: some View {
        let dark = scheme == .dark
        let ink = reversed ? Color.white : BrandMarkArt.ink(dark: dark)
        ZStack {
            Path(AIEyeArt.brackets(size)).fill(ink).stroke(ink, lineWidth: size / 141)
            Path(AIEyeArt.eyes(size, pose: pose))
                .offsetBy(dx: pupilOffset.width, dy: pupilOffset.height)
                .fill(reversed ? .white : BrandMarkArt.blues(dark: dark)[0])
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A new success token, not simply the end of progress, triggers a single blink.
struct AIEyes: View {
    let size: CGFloat
    var thinking = false
    var completion: String?
    var reversed = false
    var idleOffset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @State private var started = Date.now
    @State private var blink: Date?

    private var canAnimate: Bool {
        // AppKit-hosted views may report .background in a visible window.
        // SwiftUI schedules their timeline only while the view is visible.
        #if os(iOS)
        !reduceMotion && scenePhase != .background
        #else
        !reduceMotion
        #endif
    }

    var body: some View {
        Group {
            if canAnimate && (thinking || blink != nil) {
                TimelineView(.animation(minimumInterval: thinking ? 1/30 : 1/60)) { clock in
                    let pose = thinking ? AIEyePose.orbit(clock.date.timeIntervalSince(started))
                        : AIEyePose.blink(clock.date.timeIntervalSince(blink ?? clock.date))
                    AIEyeGlyph(size: size, pose: pose, reversed: reversed)
                }
            } else {
                AIEyeGlyph(size: size, reversed: reversed, pupilOffset: canAnimate ? idleOffset : .zero)
                    .animation(canAnimate ? .smooth(duration: idleOffset == .zero ? 0.23 : 0.13) : nil,
                               value: idleOffset)
            }
        }
        .frame(width: size, height: size)
        .onChange(of: thinking) { _, active in
            if active { started = .now; blink = nil }
        }
        .onChange(of: completion) { _, result in
            blink = result != nil && canAnimate ? .now : nil
        }
        .task(id: blink) {
            guard let token = blink else { return }
            try? await Task.sleep(for: .milliseconds(440))
            if !Task.isCancelled && blink == token { blink = nil }
        }
        .onDisappear { blink = nil }
    }
}
