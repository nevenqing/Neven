import Combine
import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum PhoneCaptureDestination {
    case collection, task
}

struct PhoneCaptureCheckpoint: Codable {
    var date: Date
    var clipboardCount: Int
    var screenshotID: String?
    // Store only source revisions and saved record IDs. Old checkpoints have
    // none of these fields and cannot accidentally spawn a task on upgrade.
    var source: PhoneCaptureDecision.Choice?
    var collectionID: UUID?
    var taskID: UUID?

    mutating func remember(_ id: UUID, for destination: PhoneCaptureDestination) {
        switch destination {
        case .collection: collectionID = id
        case .task: taskID = id
        }
    }
}

struct PhoneCaptureDecision {
    enum Choice: String, Codable {
        case screenshot, clipboard, noChange
    }

    enum Route: Equatable {
        case read(Choice)
        case reuse(UUID)
        case alreadySaved, noChange
    }

    /// A second gesture may intentionally use the same content for the other
    /// destination. Never replay an older item or a changed pasteboard.
    static func route(
        _ choice: Choice, to destination: PhoneCaptureDestination, now: Date,
        screenshotID: String?, clipboardCount: Int, hasClipboard: Bool, previous: PhoneCaptureCheckpoint?
    ) -> Route {
        let fresh: Route = choice == .noChange ? .noChange : .read(choice)
        guard let previous, let source = previous.source, source != .noChange,
              choice == .noChange || choice == source,
              (0...30).contains(now.timeIntervalSince(previous.date)) else { return fresh }
        switch source {
        case .clipboard:
            guard hasClipboard, clipboardCount == previous.clipboardCount else { return fresh }
        case .screenshot:
            guard let screenshotID, screenshotID == previous.screenshotID,
                  choice == .screenshot || clipboardCount == previous.clipboardCount else { return fresh }
        case .noChange: return fresh
        }
        let (existing, other) = destination == .task
            ? (previous.taskID, previous.collectionID) : (previous.collectionID, previous.taskID)
        if existing != nil { return .alreadySaved }
        if let other { return .reuse(other) }
        return fresh
    }

    static func choose(
        now: Date,
        screenshotID: String?,
        screenshotDate: Date?,
        clipboardCount: Int,
        hasClipboard: Bool,
        previous: PhoneCaptureCheckpoint?,
        lastObservation: (date: Date, count: Int)?
    ) -> Choice {
        let newClipboard = hasClipboard && previous?.clipboardCount != clipboardCount
        guard let screenshotID, let screenshotDate,
              screenshotID != previous?.screenshotID,
              (0...30).contains(now.timeIntervalSince(screenshotDate)) else {
            return newClipboard ? .clipboard : .noChange
        }

        // The counter has no timestamp. An older counter observed after the photo
        // was taken establishes that a subsequent copy is newer than the screenshot.
        func establishesLaterCopy(_ observedAt: Date, count: Int) -> Bool {
            observedAt >= screenshotDate && observedAt <= now && count < clipboardCount
        }
        if newClipboard {
            if let lastObservation, establishesLaterCopy(lastObservation.date, count: lastObservation.count) {
                return .clipboard
            }
            if let previous, establishesLaterCopy(previous.date, count: previous.clipboardCount) {
                return .clipboard
            }
        }
        return .screenshot
    }
}

struct PhoneCaptureMaterial {
    let text: String
    var link: URL? = nil
    var attachment: CaptureAttachment? = nil
    let origin: CaptureOrigin

    // Match the folder sync cache convention so two gestures share one image
    // on disk even before the first sync, including when offline.
    static func image(_ data: Data, title: String, origin: CaptureOrigin, in directory: URL) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?, identifier != UTType.pdf.identifier,
              let suffix = UTType(identifier)?.preferredFilenameExtension else { throw CocoaError(.fileReadCorruptFile) }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let folder = directory.appendingPathComponent("Attachments/同步附件/\(hash)", isDirectory: true)
        let file = folder.appendingPathComponent("图片." + suffix)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
        return Self(text: title, attachment: .files([file]), origin: origin)
    }

    static func reusing(_ original: Capture) -> Self? {
        guard let origin = original.origin, origin == .phoneScreenshot || origin == .phoneClipboard else { return nil }
        let body = original.category == .task ? original.taskMarkdown : original.noteMarkdown
        let text: String
        if let url = original.link, body == url.absoluteString, original.text == readingTitle(url) {
            text = url.absoluteString
        } else if let body, !body.isEmpty {
            // List and table captures already include their first line in the body.
            text = CaptureMarkdown.titleAndBody(body)?.title == original.text ? body : original.text + "\n" + body
        } else {
            text = original.text
        }
        return Self(text: text, link: original.link, attachment: original.attachment, origin: origin)
    }

    private static func readingTitle(_ url: URL) -> String {
        "稍后阅读 · " + (url.host ?? "网页")
    }

    @MainActor
    func save(to destination: PhoneCaptureDestination, in store: CaptureStore, at date: Date = Date()) -> Capture? {
        let url = CaptureClassifier.validWebURL(link) ?? CaptureClassifier.foundLink(in: text)
        let kind: CaptureKind = destination == .task ? .task :
            CaptureCategory.collection.kind(for: text, link: url, hasAttachment: attachment != nil)
        var parts = CaptureMarkdown.titleAndBody(text)
        if destination == .task, let url, text.trimmingCharacters(in: .whitespacesAndNewlines) == url.absoluteString {
            parts = (Self.readingTitle(url), url.absoluteString)
        }
        // A screenshot timestamp or a copied filename isn't a deadline.
        return store.add(text, link: url, capturedAt: date, kindOverride: kind, attachment: attachment,
                         inferDueDate: attachment == nil && url == nil, formattedBody: parts, origin: origin)
    }
}

enum BackTapGesture: String, CaseIterable {
    case double, triple

    // Only a completed trial may collapse setup; opening an install link proves nothing.
    static let trialKey = "phone.backTap.completedTrial"
    static let swapKey = "phone.backTap.swapDestinations"
    var title: String { self == .double ? "轻点两下" : "轻点三下" }

    func destination(swapped: Bool) -> PhoneCaptureDestination {
        (self == .double) != swapped ? .collection : .task
    }

    func label(swapped: Bool) -> String {
        destination(swapped: swapped) == .collection ? "收藏" : "任务"
    }
}

// The foreground trial listens only while its screen is visible. A shortcut run
// must still reach the matching intent; simply returning from Settings proves nothing.
@MainActor
final class BackTapTrial: ObservableObject {
    static let shared = BackTapTrial()
    @Published private(set) var received: Set<BackTapGesture> = []
    @Published private(set) var last: BackTapGesture?
    @Published private(set) var legacy = false
    private(set) var active = false

    func begin() {
        received.removeAll()
        last = nil
        legacy = false
        active = true
    }

    func end() { active = false }

    func observe(_ gesture: BackTapGesture?) -> Bool {
        guard active else { return false }
        last = gesture
        legacy = gesture == nil
        if let gesture { received.insert(gesture) }
        return true
    }
}
