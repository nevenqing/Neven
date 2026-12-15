import Foundation

struct PhoneCaptureCheckpoint: Codable {
    var date: Date
    var clipboardCount: Int
    var screenshotID: String?
}

struct PhoneCaptureDecision {
    enum Choice: Equatable {
        case screenshot, clipboard, noChange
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
