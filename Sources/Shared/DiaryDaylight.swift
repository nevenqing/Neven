import SwiftUI
#if os(iOS)
import UIKit
#endif

/// A continuous local clock, not an estimate of the weather or of sunrise.
/// The end colour is identical to midnight; no location access is needed.
struct DiaryDaylight: View {
    let minute: Int
    var cinema = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Light {
        let minute: Int
        let sky: Int
        let glow: Int
        init(_ minute: Int, _ sky: Int, _ glow: Int) {
            self.minute = minute
            self.sky = sky
            self.glow = glow
        }
    }
    private static let light = [
        Light(0, 0xb7bfe9, 0xddc9e8), Light(280, 0xc5c8e6, 0xf1c7c2),
        Light(390, 0xffd09f, 0xffebc0), Light(510, 0xffe6c9, 0xcaeadb),
        Light(720, 0xbcdfeb, 0xd5f1dd), Light(920, 0xcce4d4, 0xffeac0),
        Light(1090, 0xf6c5ad, 0xffdab7), Light(1180, 0xe4bdd0, 0xd4c5f1),
        Light(1310, 0xb1c4ea, 0xddd0ef), Light(1440, 0xb7bfe9, 0xddc9e8)
    ]

    private func tone(_ key: KeyPath<Light, Int>) -> Color {
        let t = min(1439, max(0, minute))
        let i = Self.light.firstIndex { $0.minute > t } ?? (Self.light.count - 1)
        let a = Self.light[i - 1], b = Self.light[i]
        let fraction = Double(t - a.minute) / Double(b.minute - a.minute)
        func channel(_ shift: Int) -> Double {
            let start = (a[keyPath: key] >> shift) & 255, end = (b[keyPath: key] >> shift) & 255
            let value = (Double(start) + fraction * Double(end - start)) / 255
            if cinema { return max(0, value * 1.65 - 0.89) }
            if scheme == .dark { return max(0.035, value * 0.63 - 0.33) }
            return value
        }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }

    var body: some View {
        let sky = tone(\.sky), light = tone(\.glow)
        let intensity = contrast == .increased ? 0.58 : 0.87
        ZStack {
            if cinema { Color.black }
            LinearGradient(colors: [sky, sky.opacity(0.65), cinema ? light : .clear],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [light, light.opacity(0.48), .clear],
                               center: UnitPoint(x: 0.12 + 0.76 * Double(minute) / 1440, y: 0.18),
                               startRadiusFraction: 0, endRadiusFraction: 0.66)
        }
        .opacity(cinema ? 1 : intensity)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Soft continuation beneath the navigation bar and paper. It does not
/// scroll, so a quick fling across short days never flashes a new full sky.
struct DiaryPaperLight: View {
    @ObservedObject var positions: DiaryReading.Positions
    let day: String
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        DiaryDaylight(minute: positions.light[day] ?? 720)
            .opacity(positions.light[day] == nil ? 0 : 0.42)
            .animation(reduced ? nil : .easeInOut(duration: 0.24), value: day)
            .allowsHitTesting(false)
    }
}

/// Detect the axis before accepting a drag. A vertical flick that starts on
/// the ruler still belongs to the enclosing diary, even during deceleration.
#if os(iOS)
private struct DiaryRulerTouch: UIViewRepresentable {
    typealias Pick = (CGFloat, CGFloat, Bool) -> Void
    let pick: Pick
    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let handler = context.coordinator
        let pan = UIPanGestureRecognizer(target: handler, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = handler
        let tap = UITapGestureRecognizer(target: handler, action: #selector(Coordinator.tap(_:)))
        tap.require(toFail: pan)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.pick = pick }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pick: Pick
        init(_ pick: @escaping Pick) { self.pick = pick }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let vector = pan.velocity(in: pan.view)
            return abs(vector.x) > abs(vector.y)
        }
        @objc func tap(_ sender: UITapGestureRecognizer) { pick(sender.location(in: sender.view).x, 0, false) }
        @objc func pan(_ sender: UIPanGestureRecognizer) {
            pick(sender.location(in: sender.view).x, -sender.translation(in: sender.view).y,
                 sender.state == .began || sender.state == .changed)
        }
    }
}
#endif

struct DiaryRuler: View {
    enum Touch { case idle, moving, fine }
    let day: String
    let index: DiaryDayIndex
    let minute: Int
    let now: Int?
    let move: (Int, Touch) -> Void
    let step: (Int) -> Void
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragging = false
    @State private var window = DiaryDayIndex.Scale.day
    #if os(iOS)
    @State private var feedback = UISelectionFeedbackGenerator()
    @State private var lastBoundary: Int?
    @State private var lastFeedback: TimeInterval = 0
    #endif

    private let margin: CGFloat = 10
    var body: some View {
        GeometryReader { box in
            let width = max(1, box.size.width - 2 * margin)
            Canvas { context, size in
                let pixel = 1 / max(1, scale)
                let baseline: CGFloat = 30
                let strong = contrast == .increased
                let tick = Color.primary.opacity(strong ? 0.8 : 0.60)
                let faint = Color.primary.opacity(strong ? 0.46 : 0.26)
                func x(_ fraction: Double) -> CGFloat { (margin + width * fraction).rounded(to: pixel) }
                func line(_ x: CGFloat, _ height: CGFloat, _ color: Color, _ width: CGFloat = 1) {
                    context.fill(Path(roundedRect: CGRect(x: x - width / 2, y: baseline - height, width: width, height: height),
                                      cornerRadius: width / 2), with: .color(color))
                }
                let fine = window != .day
                let spacing = fine ? 5 : 15
                let first = (window.start + spacing - 1) / spacing * spacing
                for m in stride(from: first, through: window.start + window.span, by: spacing) {
                    let offset = x(window.fraction(m))
                    let tall = m.isMultiple(of: fine ? 15 : 60)
                    let primary = m.isMultiple(of: fine ? 60 : 360)
                    let later = now.map { m > $0 } ?? false
                    let shade = tall ? tick : faint
                    line(offset, primary ? 20 : (tall ? 14 : 7), later ? shade.opacity(0.52) : shade, tall ? 1.35 : 1)
                    if primary {
                        let label = Text(String(format: "%02d", m / 60))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.primary.opacity(0.73))
                        context.draw(label, at: CGPoint(x: offset, y: 52))
                    }
                }
                for mark in index.marks where (window.start...window.start + window.span).contains(mark) {
                    let center = x(window.fraction(mark))
                    let dot = CGRect(x: center - 1.7, y: baseline + 4, width: 3.4, height: 3.4)
                    context.fill(Path(ellipseIn: dot), with: .color(.primary.opacity(0.68)))
                }
                let current = x(window.fraction(minute))
                line(current, dragging ? 29 : 26, Color.accentColor, dragging ? 3.4 : 2.5)
                context.fill(Path(ellipseIn: CGRect(x: current - 3, y: 1, width: 6, height: 6)), with: .color(.accentColor))
            }
            .contentShape(Rectangle())
            #if os(iOS)
            .overlay {
                DiaryRulerTouch { x, lift, down in pick(x, width: width, lift: lift, down: down) }
                    .accessibilityHidden(true)
            }
            #else
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { pick($0.location.x, width: width, lift: -$0.translation.height, down: true) }
                .onEnded { pick($0.location.x, width: width, lift: -$0.translation.height, down: false) })
            .help("左右拖动选时间，拖动时上移可微调。方向键切换前后记录")
            #endif
        }
        .frame(height: 68)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("时间刻度")
        .accessibilityValue(DiaryDayIndex.clock(minute))
        .accessibilityHint("上下轻扫切换前后记录")
        .accessibilityIdentifier("diaryRuler-" + day)
        .accessibilityAdjustableAction { direction in step(direction == .increment ? 1 : -1) }
        .accessibilityAction(named: "前一分钟") { move(max(0, minute - 1), .idle) }
        .accessibilityAction(named: "后一分钟") { move(min(1439, minute + 1), .idle) }
        #if os(macOS)
        .focusable()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        #endif
    }

    private func pick(_ x: CGFloat, width: CGFloat, lift: CGFloat, down: Bool) {
        let fraction = (x - margin) / width
        if down && lift > 40 && window == .day {
            window = .detail(at: fraction, width: width)
        } else if down && lift < 18 && window != .day {
            window = .day
        }
        let next = window.minute(at: fraction)
        #if os(iOS)
        let boundary = index.position(at: next)
        if dragging && down && lastBoundary != boundary && ProcessInfo.processInfo.systemUptime - lastFeedback > 0.12 {
            feedback.selectionChanged()
            lastFeedback = ProcessInfo.processInfo.systemUptime
        }
        if !dragging && down { feedback.prepare() }
        lastBoundary = boundary
        #endif
        dragging = down
        move(next, down ? (window == .day ? .moving : .fine) : .idle)
        if !down { window = .day }
    }
}

private extension CGFloat {
    func rounded(to unit: CGFloat) -> CGFloat { (self / unit).rounded() * unit }
}
