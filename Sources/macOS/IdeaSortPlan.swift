import Foundation

struct IdeaSortAudioChange: Codable, Equatable {
    let id: UUID
    let originalText: String
    let originalAttachment: CaptureAttachment?
    let transcript: String
    let remainingAttachment: CaptureAttachment?
    var originalNoteMarkdown: String? = nil
    var storesTranscriptInNote: Bool? = nil
}

extension IdeaSortAudioChange {
    init?(record: Capture, transcript: String) {
        guard case .files(let files) = record.attachment else { return nil }
        let remaining = files.filter { AttachmentFileKind($0) != .audio }
        self.init(id: record.id, originalText: record.text, originalAttachment: record.attachment,
                  transcript: transcript, remainingAttachment: remaining.isEmpty ? nil : .files(remaining),
                  originalNoteMarkdown: record.noteMarkdown,
                  storesTranscriptInNote: record.noteMarkdown != nil || record.noteTitle != nil ? true : nil)
    }
}

struct IdeaSortUndo: Codable, Equatable {
    var assignments: [String: String] = [:]
    var topics: [String] = []
    var sections: [String] = []
    var audio: [IdeaSortAudioChange] = []
    var pendingAudio: Bool?
}
