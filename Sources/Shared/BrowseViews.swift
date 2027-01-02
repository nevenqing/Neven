import SwiftUI
import ImageIO
import AVFoundation

extension InboxSearchMatch {
    static func highlight(_ string: String, terms: [String]) -> AttributedString {
        var result = AttributedString(string)
        for term in terms where !term.isEmpty {
            var remainder = string[...]
            while let range = remainder.localizedStandardRange(of: term), !range.isEmpty {
                if let start = AttributedString.Index(range.lowerBound, within: result),
                   let end = AttributedString.Index(range.upperBound, within: result) {
                    result[start..<end].backgroundColor = Color.yellow.opacity(0.38)
                }
                remainder = string[range.upperBound...]
            }
        }
        return result
    }
}

extension Capture {
    func deadlineColor(now: Date = .now, calendar: Calendar = .current) -> Color {
        guard kind == .task, !completed, archivedTaskStatus == nil else { return RecordTimeColor.metadata }
        return RecordTimeColor.deadline(dueDate, now: now, calendar: calendar)
    }
}

enum TaskCalendarPeriod: String, CaseIterable {
    case month = "月视图"
    case week = "周计划"

    var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    func dates(containing day: Date) -> [Date] {
        let calendar = self.calendar
        let component: Calendar.Component = self == .month ? .month : .weekOfYear
        guard let start = calendar.dateInterval(of: component, for: day)?.start else { return [] }
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let days = self == .month ? calendar.range(of: .day, in: .month, for: start)?.count ?? 0 : 7
        let cellCount = ((leading + days + 6) / 7) * 7
        return (0..<cellCount).compactMap { calendar.date(byAdding: .day, value: $0 - leading, to: start) }
    }

    func title(containing day: Date) -> String {
        guard self == .week else { return calendarText(day, format: "\(year: .defaultDigits)年\(month: .defaultDigits)月") }
        let dates = dates(containing: day)
        guard let first = dates.first, let last = dates.last else { return "" }
        let endFormat: Date.FormatString
        if calendar.isDate(first, equalTo: last, toGranularity: .month) { endFormat = "\(day: .defaultDigits)日" }
        else if calendar.isDate(first, equalTo: last, toGranularity: .year) { endFormat = "\(month: .defaultDigits)月\(day: .defaultDigits)日" }
        else { endFormat = "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日" }
        return calendarText(first, format: "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日") + " – " + calendarText(last, format: endFormat)
    }

    func step(_ direction: Int, from day: Date) -> Date {
        let calendar = self.calendar
        if self == .week {
            return calendar.date(byAdding: .weekOfYear, value: direction, to: day) ?? day
        }
        guard let start = calendar.dateInterval(of: .month, for: day)?.start,
              let next = calendar.date(byAdding: .month, value: direction, to: start),
              let days = calendar.range(of: .day, in: .month, for: next) else { return day }
        let offset = min(calendar.component(.day, from: day), days.count) - 1
        return calendar.date(byAdding: .day, value: offset, to: next) ?? day
    }
}

func calendarText(_ day: Date, format: Date.FormatString) -> String {
    day.formatted(Date.VerbatimFormatStyle(
        format: format, locale: Locale(identifier: "zh_Hans_CN"),
        timeZone: .current, calendar: .current
    ))
}

enum BrowseMode: String, Hashable {
    case list = "列表", week = "周计划", month = "月历", cards = "卡片", gallery = "画廊", timeline = "时间线"
    case categories = "分类", review = "逐条处理"

    var icon: NevenActionIcon {
        switch self {
        case .list: .list
        case .week: .week
        case .month: .calendar
        case .cards: .grid
        case .gallery: .photo
        case .timeline: .clock
        case .categories: .folder
        case .review: .stack
        }
    }
}

// Each collection type remembers its own override, even if the user chooses
// the default a second time. All custom folders share the general preference.
struct CollectionLayout: DynamicProperty {
    // The board follows the module across media filters. Keep each filter's
    // previous list/gallery preference when the user switches back.
    @AppStorage("browse.collection.categories") private var categories = false
    @AppStorage("browse.collection.gallery") private var general = false
    @AppStorage("browse.collection.visualGallery") private var visual = true
    @AppStorage("browse.collection.fileGallery") private var files = false
    @AppStorage("browse.collection.webGallery") private var web = false

    subscript(_ filter: InboxSmartFilter?) -> BrowseMode {
        get {
            if categories { return .categories }
            return switch filter {
            case .collectionImage: visual ? .gallery : .list
            case .collectionFile: files ? .gallery : .list
            case .collectionWeb: web ? .gallery : .list
            default: general ? .gallery : .list
            }
        }
        nonmutating set {
            categories = newValue == .categories
            guard !categories else { return }
            let gallery = newValue == .gallery
            switch filter {
            case .collectionImage: visual = gallery
            case .collectionFile: files = gallery
            case .collectionWeb: web = gallery
            default: general = gallery
            }
        }
    }
}

struct BrowseSwitcher: View {
    let modes: [BrowseMode]
    let current: BrowseMode
    #if os(macOS)
    var compact = false
    #endif
    let select: (BrowseMode) -> Void
    #if os(macOS)
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    #endif

    // Keep persisted layout values and test identifiers stable. The journal
    // uses the same month mode, but calls its calendar 月历.
    private func title(_ mode: BrowseMode) -> String {
        switch mode {
        case .week: "周度"
        case .month where modes.contains(.week): "月度"
        default: mode.rawValue
        }
    }

    private func identifier(_ mode: BrowseMode) -> String {
        #if os(iOS)
        if mode == .month && modes.contains(.timeline) { return "phoneDiaryToggle" }
        if mode == .week { return "phoneWeekPlan" }
        return "phoneBrowse-" + mode.rawValue
        #else
        if mode == .month && modes.contains(.week) { return "macTaskCalendar" }
        return "macBrowse-" + mode.rawValue
        #endif
    }

    var body: some View {
        #if os(iOS)
        let label = "切换视图，当前为" + title(current)
        Menu {
            Picker("切换视图", selection: Binding(get: { current }, set: { next in
                if next != current { select(next) }
            })) {
                ForEach(modes, id: \.self) { mode in
                    mode.icon.label(title(mode))
                        .accessibilityIdentifier(identifier(mode))
                        .tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            current.icon.control()
        }
        .accessibilityIdentifier("phoneBrowseMenu")
        .accessibilityLabel(label)
        #else
        HStack(spacing: 0) {
            ForEach(modes, id: \.self) { mode in
                let active = current == mode
                Button {
                    if !active { select(mode) }
                } label: {
                    mode.icon.image(NevenActionIcon.menuSide)
                    .frame(width: compact ? 29 : 32, height: 25)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .background {
                        if active {
                            Capsule().fill(scheme == .dark ? Color(white: 0.31) : .white)
                                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                                .matchedGeometryEffect(id: "active", in: pill)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(title(mode))
                .accessibilityLabel(title(mode))
                .accessibilityIdentifier(identifier(mode))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(0.065), in: Capsule())
        .animation(reduced ? nil : .snappy(duration: 0.23, extraBounce: 0.025), value: current)
        #endif
    }
}

// Decode only visible thumbnails, off the main actor. Never start a web
// request or load a full-resolution bitmap while scrolling through the grid.
private actor TileMedia {
    static let shared = TileMedia()
    final class Preview: @unchecked Sendable {
        let image: CGImage?
        let duration: String?
        init(image: CGImage? = nil, duration: String? = nil) {
            self.image = image
            self.duration = duration
        }
    }
    private let cache = NSCache<NSString, Preview>()
    init() {
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 96
    }

    func read(key: String, attachment: CaptureAttachment) async -> Preview? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard !Task.isCancelled else { return nil }
        let preview: Preview?
        switch attachment {
        case .image(let data):
            preview = decode(CGImageSourceCreateWithData(data as CFData, nil))
        case .files(let files):
            guard let url = files.first, url.isFileURL else { return nil }
            switch AttachmentFileKind(url) {
            case .image:
                preview = decode(CGImageSourceCreateWithURL(url as CFURL, nil))
            case .audio:
                let asset = AVURLAsset(url: url)
                guard let seconds = try? await asset.load(.duration).seconds,
                      seconds.isFinite, seconds >= 0, seconds < 1e9 else { return nil }
                preview = Preview(duration: String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60))
            case .video:
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 480, height: 480)
                guard let frame = try? await generator.image(at: .zero) else { return nil }
                preview = Preview(image: frame.image)
            case .document:
                return nil
            }
        }
        if let preview {
            let cost = preview.image.map { $0.bytesPerRow * $0.height } ?? 128
            cache.setObject(preview, forKey: key as NSString, cost: cost)
        }
        return preview
    }

    private func decode(_ source: CGImageSource?) -> Preview? {
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ] as CFDictionary) else { return nil }
        return Preview(image: image)
    }
}

struct CaptureTile: View {
    let record: Capture
    let title: String
    let summary: String?
    @State private var media: TileMedia.Preview?

    private var kind: AttachmentFileKind? {
        switch record.attachment {
        case .image: .image
        case .files(let files): files.first.map(AttachmentFileKind.init)
        case nil: nil
        }
    }

    var body: some View {
        let visual = kind == .image || kind == .video
        VStack(alignment: .leading, spacing: 7) {
            if visual {
                Color.primary.opacity(0.055)
                    .frame(height: 94)
                    .overlay {
                        if let image = media?.image {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        } else {
                            NevenActionIcon.photo.image().foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomLeading) {
                        if kind == .video {
                            NevenActionIcon.play.image(13).foregroundStyle(.white)
                                .padding(6).background(.black.opacity(0.45), in: Circle()).padding(5)
                        }
                    }
            } else if kind != nil || record.link != nil {
                HStack(spacing: 5) {
                    (kind == .audio ? NevenActionIcon.waveform : kind == nil ? .web : .document).image(15)
                    Text(media?.duration ?? record.link?.host ?? record.attachment?.title ?? "")
                        .lineLimit(1).truncationMode(.middle)
                }.font(.caption).foregroundStyle(.secondary)
            }
            Text(title).font(.body.weight(.medium)).lineLimit(2)
            if let summary, !summary.isEmpty, !visual {
                Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(kind == nil ? 3 : 2)
            }
            Spacer(minLength: 0)
            Text(record.createdAt, style: .date).font(.caption).foregroundStyle(RecordTimeColor.metadata).lineLimit(1)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .padding(11)
        .contentShape(Rectangle())
        .task(id: record.updatedAt) {
            media = nil
            guard let attachment = record.attachment, kind != .document else { return }
            let key = record.id.uuidString + "/" + String(record.updatedAt.timeIntervalSinceReferenceDate)
            let value = await TileMedia.shared.read(key: key, attachment: attachment)
            if !Task.isCancelled { media = value }
        }
        .onDisappear { media = nil }
    }
}
