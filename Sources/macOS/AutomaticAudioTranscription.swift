import Combine
import Foundation
import Speech

@MainActor
final class AutomaticAudioTranscription: ObservableObject {
    enum Status {
        case waiting, running, failed(String)
    }

    private struct Recording: Equatable {
        let id: UUID
        let urls: [URL]
    }

    private struct Failure {
        let recording: Recording
        let message: String
    }

    private let store: CaptureStore
    private let detailSession: InboxDetailSession
    private let recognize: @MainActor ([URL]) async throws -> String
    private var observation: AnyCancellable?
    private var job: Task<Void, Never>?
    @Published private var processing: Recording?
    @Published private var failures: [UUID: Failure] = [:]
    @Published private var unavailable: IdeaSortSpeech.Unavailable?

    init(store: CaptureStore, detailSession: InboxDetailSession,
         recognize: @escaping @MainActor ([URL]) async throws -> String = { try await IdeaSortSpeech.transcribe($0) }) {
        self.store = store
        self.detailSession = detailSession
        self.recognize = recognize
    }

    func start() {
        guard observation == nil else { return }
        observation = store.$records.sink { [weak self] _ in self?.schedule() }
    }

    func resumeAfterPermissionChange() {
        guard unavailable == .authorization, SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        unavailable = nil
        schedule()
    }

    func retry(_ id: UUID) {
        failures[id] = nil
        unavailable = nil
        schedule()
    }

    func status(for record: Capture) -> Status? {
        guard let recording = Self.recording(for: record) else { return nil }
        if processing == recording { return .running }
        if let unavailable { return .failed(unavailable.localizedDescription) }
        if let failure = failures[record.id], failure.recording == recording { return .failed(failure.message) }
        return .waiting
    }

    private func schedule() {
        guard job == nil, unavailable == nil else { return }
        job = Task { [weak self] in await self?.processQueue() }
    }

    private func processQueue() async {
        defer {
            processing = nil
            job = nil
        }
        while !Task.isCancelled, unavailable == nil,
              let next = store.records.lazy.compactMap(Self.recording).first(where: { failures[$0.id]?.recording != $0 }) {
            processing = next
            do {
                let transcript = try await recognize(next.urls)
                try Task.checkCancellation()
                guard store.records.first(where: { $0.id == next.id }).flatMap(Self.recording) == next else { continue }
                let saved = await withCheckedContinuation { continuation in
                    detailSession.flushRecord(next.id) { ready in
                        continuation.resume(returning: ready && self.store.saveAutomaticTranscript(transcript, recordings: next.urls, for: next.id))
                    }
                }
                if !saved {
                    failures[next.id] = .init(recording: next, message: "转写文字暂未保存，录音已保留。")
                } else if failures[next.id] != nil {
                    failures[next.id] = nil
                }
            } catch is CancellationError {
                return
            } catch let error as IdeaSortSpeech.Unavailable {
                unavailable = error
            } catch {
                failures[next.id] = .init(recording: next, message: error.localizedDescription)
            }
        }
    }

    private static func recording(for record: Capture) -> Recording? {
        guard case .files(let files) = record.attachment else { return nil }
        let voiceMessages = Set(record.feishuMedia?.items.compactMap { item in
            item.kind == .audio && item.transcribed != true ? item.localURL : nil
        } ?? [])
        let recordings = files.filter { voiceMessages.contains($0) || (record.category == .idea && AttachmentFileKind($0) == .audio) }
        return recordings.isEmpty ? nil : .init(id: record.id, urls: recordings)
    }
}
