import Foundation

/// Composition policy. A standalone build cannot inherit access to a signed-in
/// CLI, even when preferences are restored from a personal installation.
struct WorkspaceConfiguration: Sendable {
    static let taskConnectionKey = "neven.connections.taskDelivery"
    static let analysisKey = "neven.connections.workspaceAnalysis"

    #if NEVEN_STANDALONE
    static let current = Self(allowsPersonalConnections: false)
    #else
    static let current = Self(allowsPersonalConnections: true)
    #endif

    let allowsPersonalConnections: Bool
    var localJournalSourcesEnabled: Bool { allowsPersonalConnections }
    var clipboardCaptureByDefault: Bool { allowsPersonalConnections }
    var codexTasksEnabled: Bool { enabled(Self.taskConnectionKey) }
    var workspaceAnalysisEnabled: Bool { enabled(Self.analysisKey) }

    func enabled(_ key: String, defaults: UserDefaults = .standard) -> Bool {
        allowsPersonalConnections && (defaults.object(forKey: key) as? Bool ?? true)
    }
}
