import AVFoundation
import SwiftUI

struct IdeaAudio {
    let urls: [URL]
    let url: URL
    let containsImage: Bool
    let text: String
    let title: String
    let nextLine: String?
    private let createdAt: Date

    init?(record: Capture) {
        guard record.category == .idea, case .files(let files) = record.attachment else { return nil }
        let recordings = files.filter { AttachmentFileKind($0) == .audio }
        guard let first = recordings.first else { return nil }
        urls = recordings
        url = first
        containsImage = files.contains { AttachmentFileKind($0) == .image }
        createdAt = record.createdAt

        let body = record.noteBody
        text = record.noteMarkdown != nil || record.noteTitle != nil
            ? body : record.noteContentForSearch.filter { !$0.isEmpty }.joined(separator: "\n\n")
        title = record.noteTitle ?? record.capturedNoteTitle ?? "语音笔记"
        nextLine = body.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    var hasMeaningfulText: Bool { !text.isEmpty }

    var recordedAt: String {
        createdAt.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日 \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "zh_Hans_CN"), timeZone: .current, calendar: .current
        ))
    }

    var subtitle: String? { hasMeaningfulText ? nextLine : recordedAt }

    static func durationText(_ seconds: Double) -> String {
        let rounded = seconds.rounded()
        guard seconds >= 0, rounded.isFinite, rounded < Double(Int.max) else { return "–:––" }
        let whole = Int(rounded)
        return String(format: "%ld:%02ld", whole / 60, whole % 60)
    }

    func totalDuration() async -> String? {
        var seconds = 0.0
        for url in urls {
            guard !Task.isCancelled, let file = AttachmentPreview.readableFile(url),
                  let length = try? await AVURLAsset(url: file).load(.duration).seconds,
                  length.isFinite, length > 0 else { return nil }
            seconds += length
        }
        return Self.durationText(seconds)
    }
}

struct IdeaAudioBadge: View {
    let audio: IdeaAudio
    @State private var duration: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform").font(.system(size: 13))
            if let duration {
                Text(verbatim: duration).font(.system(size: 11).monospacedDigit())
            }
        }
        .fixedSize()
        .foregroundStyle(SuishouTheme.muted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(duration.map { "语音附件，" + $0 } ?? "语音附件")
        .accessibilityIdentifier("ideaAudioBadge-" + audio.url.lastPathComponent)
        .task(id: audio.urls) {
            duration = nil
            let total = await audio.totalDuration()
            if !Task.isCancelled { duration = total }
        }
    }
}
