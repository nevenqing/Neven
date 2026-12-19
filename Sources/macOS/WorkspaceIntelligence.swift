import Foundation

struct IdeaSortFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Requests carry only content and the required response shape. No delivery
/// destinations, shell options, model identifiers or agent permissions.
struct WorkspaceAnalysisRequest: Sendable {
    enum Purpose: Sendable {
        case workspaceQuery, workspaceAnswer, workspaceSummary, classification
        case journal, journalFeishuSummary

        var isJournal: Bool {
            switch self {
            case .journal, .journalFeishuSummary: true
            default: false
            }
        }
    }
    let purpose: Purpose
    let prompt: String
    let schema: String
}

protocol WorkspaceContentProvider: Sendable {
    var name: String { get }
    var canWriteJournal: Bool { get }
    var usesLocalWorkspace: Bool { get }
    func response(for request: WorkspaceAnalysisRequest) async throws -> Data
}

extension WorkspaceContentProvider {
    var canWriteJournal: Bool { true }
    var usesLocalWorkspace: Bool { false }
}

enum WorkspaceIntelligenceError: LocalizedError {
    case unavailable, invalidResponse, failed, service(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "未启用内容分析服务。"
        case .invalidResponse: "AI 未返回可用结果，请重试。"
        case .failed: "内容分析失败，请稍后重试。"
        case .service(let message): message
        }
    }
}

enum WorkspaceIntelligence {
    // Scoped injection follows child tasks (including batched queries). There
    // is no process-wide mutable override and no fallback to another service.
    @TaskLocal static var pinned: AIContentService?
    @TaskLocal static var provider: (any WorkspaceContentProvider)? = SelectedContentProvider()

    static func run<Response: Decodable>(
        _ prompt: String, schema: String, as type: Response.Type, purpose: WorkspaceAnalysisRequest.Purpose
    ) async throws -> Response {
        try Task.checkCancellation()
        guard let provider else { throw WorkspaceIntelligenceError.unavailable }
        let data: Data
        do {
            data = try await provider.response(for: .init(purpose: purpose, prompt: prompt, schema: schema))
        } catch is CancellationError { throw CancellationError() }
        catch let error as WorkspaceIntelligenceError { throw error }
        catch { throw WorkspaceIntelligenceError.failed }
        try Task.checkCancellation()
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw WorkspaceIntelligenceError.invalidResponse }
    }
}
