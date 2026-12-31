import SwiftUI
import Combine
#if os(iOS)
import UIKit
#endif

/// The full-screen replay always uses white captions on a dark image.
struct DiaryDaylight: View {
    let minute: Int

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
            return max(0, value * 1.65 - 0.89)
        }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }

    var body: some View {
        let sky = tone(\.sky), light = tone(\.glow)
        ZStack {
            Color.black
            LinearGradient(colors: [sky, sky.opacity(0.65), light],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [light, light.opacity(0.48), .clear],
                               center: UnitPoint(x: 0.12 + 0.76 * Double(minute) / 1440, y: 0.18),
                               startRadiusFraction: 0, endRadiusFraction: 0.66)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The light belongs to the text on the page. It is never written back as a
/// timestamp, used to move the clock, or used as evidence about the weather.
struct DiaryLight: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ hex: Int) {
        red = Double(hex >> 16) / 255
        green = Double((hex >> 8) & 255) / 255
        blue = Double(hex & 255) / 255
    }

    private init(_ r: Double, _ g: Double, _ b: Double) {
        red = r; green = g; blue = b
    }

    func blended(to end: Self, by amount: CGFloat) -> Self {
        let t = Double(min(1, max(0, amount)))
        if t == 0 || self == end { return self }
        if t == 1 { return end }
        return .init(red + (end.red - red) * t, green + (end.green - green) * t, blue + (end.blue - blue) * t)
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var luminance: Double {
        func channel(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }
    var night: Bool { luminance < 0.18 }
    var appearance: ColorScheme { night ? .dark : .light }
    var accent: Color {
        if (0.08...0.42).contains(luminance) { return night ? .white : .black }
        return night ? Color(red: 0.69, green: 0.83, blue: 1) : Color(red: 0.11, green: 0.30, blue: 0.59)
    }

    static let midnight = DiaryLight(0x0b142b)
    static let neutral = DiaryLight(0xeff1ee)
    private static let hours: [(Int, Self)] = [
        (0, midnight), (255, .init(0x152644)), (315, .init(0x374663)),
        (350, .init(0x996a62)), (383, .init(0xffdbb4)), (465, .init(0xfff4dc)),
        (595, .init(0xfffcf5)), (735, .init(0xe4f2fa)), (875, .init(0xe6f0f4)),
        (960, .init(0xffedd3)), (1038, .init(0xffd59c)), (1060, .init(0xffbf80)),
        (1090, .init(0x965b54)), (1122, .init(0x243858)), (1216, .init(0x192a47)),
        (1356, .init(0x101c36)), (1440, midnight)
    ]

    static func at(_ minute: Int) -> Self {
        let time = min(1440, max(0, minute))
        let i = hours.firstIndex { $0.0 >= time } ?? hours.count - 1
        guard i > 0 else { return midnight }
        let (a, start) = hours[i - 1], (b, end) = hours[i]
        return start.blended(to: end, by: CGFloat(time - a) / CGFloat(b - a))
    }

    // Reserve the middle luminances for the gutter. Even a very long
    // paragraph at sunset has a solid, readable background under every line.
    func paper(dark: Bool, contrast: Bool) -> Self {
        if night {
            let shade = min(1, (contrast ? 0.12 : 0) + max(0, (luminance - 0.041) * 3.8))
            return blended(to: .midnight, by: shade)
        }
        let sunlight = blended(to: .init(0xffe9d3), by: max(0, (0.57 - luminance) * 2))
        return dark && !contrast ? sunlight.blended(to: .init(0x998674), by: 0.19) : sunlight
    }

    // The dial can stop on any minute of dawn or dusk. Ease through the
    // ink change instead of snapping from writing-paper white to dark blue.
    func clock(dark: Bool, contrast: Bool) -> Self {
        let paper = paper(dark: dark, contrast: contrast)
        guard !contrast else { return paper }
        let t = min(1, abs(luminance - 0.18) / (night ? 0.12 : 0.32))
        return blended(to: paper, by: t * t * (3 - 2 * t))
    }

    static func reading(_ label: String?, after lastMinute: Int = 0) -> Self? {
        if let minute = DiaryJourney.minute(label) { return at(minute) }
        // An approximate label may sort after a late exact reading in that
        // period. Keep its sky from jumping back to midday after a sunset.
        let sample: Int
        switch label {
        case "凌晨", "跨日": sample = 0
        case "清晨", "早晨": sample = 440
        case "上午": sample = 590
        case "中午": sample = 745
        case "下午": sample = 895
        case "傍晚": sample = 1038
        case "晚上", "夜晚": sample = 1220
        default: return nil
        }
        return at(max(sample, lastMinute))
    }
}

/// All geometry is local to the leaf. It changes with layout (including
/// enlarged type, edits and disclosures), never with the scroll offset.
struct DiaryLightPath: Equatable {
    static let transition: CGFloat = 120
    struct Stop: Equatable {
        let y: CGFloat
        let light: DiaryLight
    }
    private(set) var stops: [Stop] = []
    var first: DiaryLight { stops.first?.light ?? .neutral }
    var last: DiaryLight { stops.last?.light ?? .neutral }

    mutating func append(_ light: DiaryLight, from top: CGFloat, to bottom: CGFloat) {
        guard top.isFinite, bottom.isFinite, bottom >= top else { return }
        let y = max(top, stops.last?.y ?? top)
        if let previous = stops.last {
            let gap = y - previous.y
            if previous.light == light {
                if stops.count > 1, stops[stops.count - 2].light == light { stops.removeLast() }
            } else if gap > 2 {
                let from = previous.light
                let crossing = from.night != light.night
                // Keep sunrise and dusk in the space between the two accounts.
                // Traversing the same distance backwards produces identical light.
                let intervals = crossing ? 12 : 4
                for part in 1..<intervals {
                    let f = CGFloat(part) / CGFloat(intervals)
                    let t = f * f * (3 - 2 * f)
                    var sky = from.blended(to: light, by: t)
                    if crossing {
                        let hour = from.night ? t : 1 - t
                        let tint = DiaryLight(0x835b80).blended(to: .init(0xffac77), by: hour)
                        sky = sky.blended(to: tint, by: 2.2 * t * (1 - t))
                    }
                    stops.append(.init(y: previous.y + gap * f, light: sky))
                }
            }
        }
        if stops.last?.light != light { stops.append(.init(y: y, light: light)) }
        if let end = stops.last, bottom > end.y { stops.append(.init(y: bottom, light: light)) }
    }

    func sample(_ y: CGFloat) -> DiaryLight {
        var low = 0, high = stops.count
        while low < high {
            let mid = (low + high) / 2
            if stops[mid].y <= y { low = mid + 1 } else { high = mid }
        }
        if low == 0 { return first }
        if low == stops.count { return last }
        let a = stops[low - 1], b = stops[low]
        return a.light.blended(to: b.light, by: (y - a.y) / (b.y - a.y))
    }

    func gradient(height: CGFloat) -> LinearGradient {
        let scale = max(1, height)
        var colors = [Gradient.Stop(color: sample(0).color, location: 0)]
        for step in stops where step.y > 0 && step.y < scale {
            colors.append(.init(color: step.light.color, location: step.y / scale))
        }
        colors.append(.init(color: sample(scale).color, location: 1))
        return LinearGradient(stops: colors, startPoint: .top, endPoint: .bottom)
    }
}

/// A single landing point for each part of this particular day. The menu
/// never offers an empty time slot or manufactures a timestamp for a note.
struct DiaryLandmark: Identifiable, Equatable {
    // ForEach already owns the row UUID including its surrounding space.
    // Give the words a distinct scroll identity so they land at the top.
    struct Target: Hashable { let id: UUID }
    let id: UUID
    let period: String
    let title: String

    init?(_ page: DiaryStory.Moment) {
        guard let text = page.time else { return nil }
        let minute = DiaryJourney.minute(text)
        if let minute {
            switch minute {
            case ..<330: period = "凌晨"
            case ..<540: period = "清晨"
            case ..<690: period = "上午"
            case ..<840: period = "中午"
            case ..<1020: period = "下午"
            case ..<1100: period = "傍晚"
            case ..<1200: period = "入夜"
            case ..<1320: period = "晚上"
            default: period = "深夜"
            }
        } else {
            guard DiaryLight.reading(text) != nil, text != "跨日" else { return nil }
            period = text
        }
        id = page.id
        let place = page.stop?.place ?? (page.images.isEmpty ? nil : page.place)
        title = [period, minute == nil ? nil : text, place].compactMap { $0 }.joined(separator: "  ")
    }

    var icon: NevenActionIcon {
        switch period {
        case "凌晨", "入夜", "晚上", "夜晚", "深夜": return .moon
        default: return .sun
        }
    }
}

final class DiaryTimeGuide: ObservableObject {
    struct Reading: Equatable {
        var day = ""
        var choices: [DiaryLandmark] = []
        var current: DiaryLandmark?
    }
    @Published fileprivate var reading = Reading()
    let jump = PassthroughSubject<UUID, Never>()
}

struct DiaryTimeMenu: View {
    @ObservedObject var guide: DiaryTimeGuide
    let day: String

    var body: some View {
        let page = guide.reading
        if page.day == day, page.choices.count > 1 {
            let title = page.current?.period ?? "时段"
            let icon = page.current?.icon ?? .clock
            Menu {
                ForEach(page.choices) { item in
                    Button { guide.jump.send(item.id) } label: { item.icon.label(item.title) }
                }
            } label: {
                #if os(macOS)
                icon.label(title, size: 15).labelStyle(.titleAndIcon)
                #else
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        icon.image(16)
                        Text(title).font(.subheadline.weight(.medium))
                        NevenActionIcon.down.image(10)
                    }.fixedSize()
                    icon.image(17)
                }
                .frame(minWidth: NevenActionIcon.target, minHeight: NevenActionIcon.target)
                .contentShape(Rectangle())
                #endif
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .frame(width: 80)
            #else
            .menuIndicator(.hidden)
            #endif
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("跳转到时段").accessibilityValue(title)
            .accessibilityIdentifier("diaryPeriod")
        }
    }
}

private struct DiaryLightMarks: PreferenceKey {
    struct Mark {
        let light: DiaryLight
        let landmark: DiaryLandmark?
        let bounds: Anchor<CGRect>
    }
    static var defaultValue: [Mark] { [] }
    static func reduce(value: inout [Mark], nextValue: () -> [Mark]) { value.append(contentsOf: nextValue()) }
}

private struct DiaryLightLeaves: PreferenceKey {
    struct Page {
        var path = DiaryLightPath()
        var choices: [DiaryLandmark] = []
        var offsets: [CGFloat] = []
    }
    struct Leaf {
        let day: String
        let page: Page
        let bounds: Anchor<CGRect>
    }
    static var defaultValue: [Leaf] { [] }
    static func reduce(value: inout [Leaf], nextValue: () -> [Leaf]) { value.append(contentsOf: nextValue()) }
}

private struct DiaryTwilight: PreferenceKey {
    static var defaultValue: Bool? { nil }
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if let night = nextValue() { value = night }
    }
}

private struct DiaryReadingMode: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    var diaryDimmed: Bool {
        get { self[DiaryReadingMode.self] }
        set { self[DiaryReadingMode.self] = newValue }
    }
}

private struct DiaryLeaf: ViewModifier {
    let day: String
    @Environment(\.colorScheme) private var theme
    @State private var lastNight: Bool?

    func body(content: Content) -> some View {
        // Supplemental records, status, and the end-of-stream caption follow
        // the last passage. Never derive the next sunrise from that override.
        content.environment(\.diaryDimmed, theme == .dark)
            .environment(\.colorScheme, lastNight.map { $0 ? .dark : .light } ?? theme)
            .onPreferenceChange(DiaryTwilight.self) { lastNight = $0 }
            .backgroundPreferenceValue(DiaryLightMarks.self) { marks in
                GeometryReader { box in
                    let page = Self.diaryPage(marks, in: box)
                    page.path.gradient(height: box.size.height)
                        .anchorPreference(key: DiaryLightLeaves.self, value: .bounds) { [.init(day: day, page: page, bounds: $0)] }
                        .transaction { $0.animation = nil }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    private static func diaryPage(_ marks: [DiaryLightMarks.Mark], in box: GeometryProxy) -> DiaryLightLeaves.Page {
        var page = DiaryLightLeaves.Page()
        for (i, mark) in marks.enumerated() {
            let rect = box[mark.bounds]
            guard rect.height > 0 else { continue }
            // Blend similar passages across the text itself. Only reserve a
            // clear gutter for the changes between dark and light ink.
            let inset = min(80, rect.height * 0.48)
            let before = i > 0 && marks[i - 1].light.night == mark.light.night
            let after = i + 1 < marks.count && marks[i + 1].light.night == mark.light.night
            page.path.append(mark.light, from: rect.minY + (before ? inset : 0), to: rect.maxY - (after ? inset : 0))
            if let item = mark.landmark, !page.choices.contains(where: { $0.period == item.period }) {
                page.choices.append(item)
                page.offsets.append(rect.minY)
            }
        }
        return page
    }
}

extension View {
    /// Apply before the outer spacing so the light changes only between text blocks.
    func diaryLight(_ light: DiaryLight, landmark: DiaryLandmark? = nil) -> some View {
        self.foregroundStyle(.primary)
            .tint(light.accent)
            .environment(\.colorScheme, light.appearance)
            .preference(key: DiaryTwilight.self, value: light.night)
            .anchorPreference(key: DiaryLightMarks.self, value: .bounds) { [.init(light: light, landmark: landmark, bounds: $0)] }
    }

    @ViewBuilder func diaryLeaf(_ active: Bool = true, day: String = "") -> some View {
        if active { modifier(DiaryLeaf(day: day)) } else { self }
    }

    /// Only the leaves, not every text view, reach the scrolling viewport.
    /// The matching colours at either end also cover inset and bounce areas.
    @ViewBuilder func diaryBackdrop(_ active: Bool, reading: DiaryReading, line: CGFloat) -> some View {
        if active {
            backgroundPreferenceValue(DiaryLightLeaves.self) { leaves in
                GeometryReader { box in
                    DiaryPaperLight(leaves: leaves, box: box, positions: reading.positions, day: reading.selected, line: line)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        } else { self }
    }
}

private struct DiaryPaperLight: View {
    let leaves: [DiaryLightLeaves.Leaf]
    let box: GeometryProxy
    let positions: DiaryReading.Positions
    let day: String
    let line: CGFloat

    var body: some View {
        let path = backdrop()
        let top = path.sample(0), bottom = path.sample(box.size.height)
        path.gradient(height: box.size.height)
            .transaction { $0.animation = nil }
            .onChange(of: top, initial: true) { _, light in positions.top.set(light) }
            .onChange(of: bottom, initial: true) { _, light in positions.bottom.set(light) }
            .onChange(of: outline(), initial: true) { _, value in
                if positions.guide.reading != value { positions.guide.reading = value }
            }
    }

    private func outline() -> DiaryTimeGuide.Reading {
        guard let leaf = leaves.first(where: { $0.day == day }) else { return .init() }
        // A time of day follows the first readable passage. The date can
        // look further ahead, but its guide must not skip a short paragraph.
        let y = min(52, line) - box[leaf.bounds].minY
        let current = leaf.page.offsets.lastIndex { $0 <= y }.map { leaf.page.choices[$0] }
        return .init(day: day, choices: leaf.page.choices, current: current)
    }

    private func backdrop() -> DiaryLightPath {
        var result = DiaryLightPath()
        let height = box.size.height
        for leaf in leaves {
            let rect = box[leaf.bounds]
            let start = rect.minY, end = rect.maxY
            let path = leaf.page.path
            guard !path.stops.isEmpty else { continue }
            result.append(path.first, from: start, to: start)
            if start <= 0 && end >= 0 { result.append(path.sample(-start), from: 0, to: 0) }
            if start <= height && end >= height { result.append(path.sample(height - start), from: height, to: height) }
            result.append(path.last, from: end, to: end)
        }
        return result
    }
}

/// Keep per-pixel scrolling out of the diary model and the editable content.
final class DiaryEdgeLight: ObservableObject {
    @Published private(set) var value = DiaryLight.neutral
    func set(_ value: DiaryLight) {
        if self.value != value { self.value = value }
    }
}

struct DiaryChrome<Content: View>: View {
    @ObservedObject var edge: DiaryEdgeLight
    let active: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var theme

    var body: some View {
        content()
            .background(active ? edge.value.color : .clear)
            .environment(\.colorScheme, active ? edge.value.appearance : theme)
    }
}

/// A still wash of light and a few fixed stars move with the paper. No
/// tickers, random values during layout, or animation loops while reading.
struct DiaryAtmosphere: View {
    let light: DiaryLight
    var seed = 0
    var horizon = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast != .increased {
            let night = light.night
            Canvas { context, size in
                let w = size.width, h = size.height
                let sun = CGPoint(x: w * (seed.isMultiple(of: 2) ? 0.8 : 0.22), y: h * 0.5)
                let strength: Double = h < 190 ? 0.42 : 1
                let glow = night ? Color(red: 0.38, green: 0.57, blue: 0.94).opacity(0.14 * strength)
                    : Color.white.opacity(0.38 * strength)
                context.fill(Path(CGRect(origin: .zero, size: size)),
                             with: .radialGradient(Gradient(colors: [glow, glow.opacity(0)]),
                                                   center: sun, startRadius: 0, endRadius: max(80, w * 0.65)))
                guard night else { return }
                for n in 0..<min(125, Int(w * h / 3900)) {
                    let x = CGFloat((n * 719 + seed * 47) % 997) / 997
                    let y = CGFloat((n * n * 59 + n * 113 + seed * 73) % 991) / 991
                    let dim = x > 0.88 || x < 0.10 || horizon ? 0.53 : 0.23
                    let side: CGFloat = n.isMultiple(of: 5) ? 1.7 : 1
                    let dot = CGRect(x: w * x, y: h * y, width: side, height: side)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(dim)))
                }
                if horizon {
                    for layer in 0..<3 {
                        var ridge = Path()
                        ridge.move(to: CGPoint(x: 0, y: h))
                        let steps = max(16, Int(w / 23))
                        for n in 0...steps {
                            let x = CGFloat(n) / CGFloat(steps)
                            let variation = CGFloat((n * n * 13 + n * (17 + seed) + layer * 11) % 31) / 158
                            let depth = 0.2 + abs(x - 0.48) * 0.87 + variation
                            ridge.addLine(to: CGPoint(x: w * x, y: h - h * depth * (1 - CGFloat(layer) * 0.32)))
                        }
                        ridge.addLine(to: CGPoint(x: w, y: h))
                        ridge.closeSubpath()
                        let tint = [0x394f70, 0x243a5d, 0x0b142b][layer]
                        context.fill(ridge, with: .color(DiaryLight(tint).color.opacity(0.52)))
                    }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.22),
                                         .init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                                  startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false).accessibilityHidden(true)
        }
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
    let ink: Color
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
                line(current, dragging ? 29 : 26, ink, dragging ? 3.4 : 2.5)
                context.fill(Path(ellipseIn: CGRect(x: current - 3, y: 1, width: 6, height: 6)), with: .color(ink))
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
