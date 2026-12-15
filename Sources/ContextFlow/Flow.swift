import Foundation

let flowTitle = "我的点滴"
let flowPeriods = ["今天", "近 7 天", "近 30 天", "全部"]

struct FlowMethod: Sendable {
    let origin: CaptureOrigin
    let title: String
    let icon: String
    init(_ origin: CaptureOrigin, _ title: String, _ icon: String) {
        self.origin = origin
        self.title = title
        self.icon = icon
    }
}

enum FlowSource: Int, CaseIterable, Identifiable, Sendable {
    case watch, phone, mac, wechat, feishu
    var id: Int { rawValue }
    var name: String { ["Apple Watch", "iPhone", "Mac", "微信", "飞书"][rawValue] }
    var tone: Int { [0x5782fa, 0x469de8, 0x6675ec, 0x20b87e, 0x278aff][rawValue] }
    var methods: [FlowMethod] { Self.groups[rawValue] }
    // A clipboard is a capture method on its originating device, never a separate source.
    private static let groups: [[FlowMethod]] = [
        [.init(.watchVoice, "语音录入", "waveform")],
        [.init(.phoneInput, "直接输入", "keyboard"), .init(.phoneVoice, "语音", "mic.fill"),
         .init(.phoneScreenshot, "截图", "viewfinder"), .init(.phoneShare, "系统分享", "square.and.arrow.up"),
         .init(.phoneClipboard, "剪贴板", "doc.on.clipboard.fill")],
        [.init(.macQuick, "快捷输入", "command"), .init(.macClipboard, "剪贴板", "doc.on.clipboard.fill"),
         .init(.macDrop, "拖拽收集", "cursorarrow"),
         .init(.macSelection, "划词", "text.quote"), .init(.macMemo, "笔记输入", "square.and.pencil")],
        [.init(.wechatDirect, "单聊", "person.fill"), .init(.wechatGroup, "群聊", "person.2.fill"),
         .init(.wechatChat, "其他聊天", "bubble.left.and.bubble.right.fill")],
        [.init(.feishuMessage, "消息", "bubble.left.fill"), .init(.feishuMeeting, "会议", "video.fill"),
         .init(.feishuCalendar, "日程", "calendar"), .init(.feishuJournal, "其他记录", "doc.text")]
    ]
    static let byOrigin = Dictionary(uniqueKeysWithValues: allCases.flatMap { source in
        source.methods.map { ($0.origin, source) }
    })
}

enum FlowDestination: Int, CaseIterable, Identifiable, Sendable {
    case note, task, bookmark, diary
    var id: Int { rawValue }
    var name: String { ["笔记", "任务", "收藏", "日记"][rawValue] }
    var meaning: String { ["我想到的", "我要做的", "我发现的", "我经历的"][rawValue] }
    var icon: String { ["note.text", "checkmark", "bookmark.fill", "book.closed.fill"][rawValue] }
    var tone: Int { [0xe09a16, 0x4378ed, 0xf37257, 0x8e6ce3][rawValue] }
    var unit: String { self == .diary ? "天" : "条" }
    func caption(_ count: Int) -> String { num(count) + " " + unit + name }
    init(_ category: CaptureCategory) {
        switch category {
        case .task: self = .task
        case .collection: self = .bookmark
        case .idea, .memo: self = .note
        }
    }
}

enum FlowEndpoint: Hashable, Identifiable, Sendable {
    case source(FlowSource)
    case destination(FlowDestination)
    var id: Self { self }
    var name: String {
        switch self {
        case .source(let source): source.name
        case .destination(let destination): destination.name
        }
    }
}

enum FlowLink: Hashable, Sendable {
    case record(UUID)
    case journal(String)
}

func num(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "zh_CN"))) }

/// A short, explicitly illustrated story. It never mutates or samples the user's text.
enum FlowStory: Int, CaseIterable, Sendable {
    case voice, schedule, article, journal
    static let duration = 7.9
    static let seenKey = "flow.story.v2.seen"
    private static let cuts = [0.0, 1.86, 3.55, 5.04, 7.18]
    var start: Double { Self.cuts[rawValue] }
    var length: Double { Self.cuts[rawValue + 1] - start }
    var sources: [FlowSource] {
        switch self {
        case .voice: [.watch]
        case .schedule: [.mac]
        case .article: [.phone]
        case .journal: [.wechat, .feishu]
        }
    }
    var destination: FlowDestination { [FlowDestination.note, .task, .bookmark, .diary][rawValue] }
    var example: String {
        ["想做一支会写日记的录音笔", "明天下午三点 和客户开会", "如何设计好用的 AI 产品", "把今天的两件事写进同一篇日记"][rawValue]
    }
    var result: String {
        ["会写日记的录音笔", "明天 15:00 开会", "一篇设计文章", "同一天的两件事"][rawValue]
    }
    static let outro = FlowStory.journal.start + FlowStory.journal.length
    static func scene(at time: Double) -> Self? {
        time < outro ? allCases.last { time >= $0.start } ?? .voice : nil
    }
    func progress(_ time: Double) -> Double { max(0, min(1, (time - start) / length)) }
}

#if os(macOS)
import AppKit
import SceneKit

let flowCanvas = CGSize(width: 1140, height: 744)

/// Coordinates stay in points until the minimum width, then scale together.
struct FlowLayout {
    let size: CGSize
    let scale: F
    init(_ raw: CGSize) {
        scale = min(1.25, max(0.01, min(raw.width / 775, raw.height / 545)))
        let base = min(1, scale)
        size = CGSize(width: max(775, raw.width / base), height: max(545, raw.height / base))
    }
    var zoom: F { min(1, scale) }
    var width: F { size.width }
    var height: F { size.height }
    var margin: F { max(20, (width - min(1260, width * 0.93)) / 2) }
    var top: F { max(96, height / 2 - 298) }
    var bottom: F { min(height - 104, height / 2 + 270) }
    var middle: F { (top + bottom) / 2 }
    var row: F { (bottom - top) / F(FlowSource.allCases.count) }
    var unit: F { min(1.14, min(row / 78, (width - 2 * margin) / 900)) }
    var hub: P { P(x: width / 2 - 4, y: middle - 9) }
    var sourceWidth: F { min(228, max(180, (width - margin * 2) * 0.223)) }
    var targetWidth: F { min(227, max(176, (width - margin * 2) * 0.217)) }
    func source(_ i: FlowSource) -> R {
        let h = min(90, row - 4)
        return R(x: margin, y: top + row * (F(i.rawValue) + 0.5) - h/2, width: sourceWidth, height: h)
    }
    func model(_ i: FlowSource) -> P {
        P(x: margin + 38 * unit, y: source(i).midY)
    }
    func destination(_ d: FlowDestination) -> R {
        let step = (bottom - top) / F(FlowDestination.allCases.count)
        let h = min(96, step - 13)
        return R(x: width - margin - targetWidth, y: top + step * (F(d.rawValue) + 0.5) - h/2, width: targetWidth, height: h)
    }
    var tabs: R { center(P(x: width/2, y: 38), min(314, width * 0.32), 34) }
    var back: R { R(x: margin, y: 21, width: 34, height: 34) }
    var theme: R { R(x: width - margin - 34, y: 21, width: 34, height: 34) }
    var replay: R { R(x: theme.minX - 90, y: 21, width: 80, height: 34) }
    var pause: R { R(x: replay.minX - 40, y: 21, width: 34, height: 34) }
    var info: P { P(x: width - margin - 17, y: height - 33) }
    var markSide: F { 116 * unit }
    var markCenter: P { hub.move(0, -2 * unit) }
    var markDot: P { markCenter.move(markSide * 0.25875, markSide * 0.179625) }
    func incoming(_ source: FlowSource) -> FlowStream {
        let card = self.source(source)
        return FlowStream(P(x: card.maxX + 7, y: card.midY), markDot)
    }
    func outgoing(_ d: FlowDestination) -> FlowStream {
        let card = destination(d)
        return FlowStream(markDot, P(x: card.minX - 13, y: card.midY))
    }
}

struct FlowStream {
    let a: P, b: P, c: P, d: P
    init(_ start: P, _ end: P) {
        a = start
        d = end
        let dx = end.x - start.x
        b = start.move(dx * 0.5, 0)
        c = end.move(-dx * 0.49, 0)
    }
    func at(_ t: F) -> P {
        let v = 1 - t
        let s = v*v*v, u = 3*v*v*t, w = 3*v*t*t, z = t*t*t
        return P(x: a.x*s + b.x*u + c.x*w + d.x*z, y: a.y*s + b.y*u + c.y*w + d.y*z)
    }
    func path(_ lo: F = 0, _ hi: F = 1) -> CGPath {
        let p = CGMutablePath()
        p.move(to: at(lo))
        func control(_ t: F, _ sign: F) -> P {
            let left = at(t - 0.001), right = at(t + 0.001)
            let k = (hi-lo) * sign * (500/3)
            return at(t).move((right.x - left.x) * k, (right.y - left.y) * k)
        }
        p.addCurve(to: at(hi), control1: control(lo, 1), control2: control(hi, -1))
        return p
    }
}

struct FlowPalette {
    let dark: Bool
    var fg: C { col(dark ? 0xf8f7f3 : 0x1b1c20) }
    var sub: C { col(dark ? 0xbbbbb8 : 0x62635f) }
    var muted: C { col(dark ? 0xa1a19f : 0x777773) }
    var blue: C { col(dark ? 0x93adff : 0x4166ed) }
    var hair: C { col(dark ? 0xebeae8 : 0x343434, 0.105) }
    func color(_ value: Int) -> C { rgb(col(value), .white, dark ? 0.18 : 0) }
}

struct FlowFrame {
    var layout = FlowLayout(flowCanvas)
    var period = 3
    var stats = FlowStatistics()
    var loaded = false
    var dark = false
    var reduced = false
    var paused = false
    var time = FlowStory.duration
    var hover: FlowEndpoint?
    var highlightTime: Double = 1
    var intro: Bool { time < FlowStory.duration }
    var scene: FlowStory? { intro ? FlowStory.scene(at: time) : nil }
    var progress: F { scene?.progress(time) ?? 0 }
    var palette: FlowPalette { FlowPalette(dark: dark) }
    var values: FlowCounts { stats.library.counts[period] }
    var active: Bool { !reduced && ((intro && !paused) || (!intro && highlightTime < 0.62)) }
    var focus: F { reduced ? 1 : smooth(highlightTime / 0.16) }
    func exampleResult(_ d: FlowDestination) -> FlowStory? {
        guard let scene else { return nil }
        return FlowStory.allCases.last {
            $0.destination == d && ($0.rawValue < scene.rawValue || ($0 == scene && progress >= 0.73))
        }
    }
    func matches(_ s: FlowSource) -> Bool {
        if intro { return scene?.sources.contains(s) == true }
        switch hover {
        case .source(let from): return from == s
        case .destination(let to): return values.routes[s]?[to] != nil
        case nil: return true
        }
    }
    func matches(_ d: FlowDestination) -> Bool {
        if intro { return scene?.destination == d }
        switch hover {
        case .source(let from): return values.routes[from]?[d] != nil
        case .destination(let to): return to == d
        case nil: return true
        }
    }
    func amount(_ s: FlowSource) -> Int {
        if case .destination(let d) = hover { return values.routes[s]?[d] ?? 0 }
        return values.sources[s] ?? 0
    }
    func amount(_ d: FlowDestination) -> Int {
        if case .source(let s) = hover {
            if d == .diary { return values.diaryDays[s] ?? 0 }
            return values.routes[s]?[d] ?? 0
        }
        return values.destinations[d] ?? 0
    }
    mutating func setFocus(_ endpoint: FlowEndpoint?) {
        guard hover != endpoint else { return }
        hover = endpoint
        highlightTime = reduced || endpoint == nil ? 1 : 0
    }
    mutating func advance(_ dt: Double) {
        if intro && !paused { time = min(FlowStory.duration, time + dt) }
        if !intro { highlightTime = min(1, highlightTime + dt) }
    }
}
#endif

#if os(iOS)
let flowFeeds = FlowSource.allCases
#endif
