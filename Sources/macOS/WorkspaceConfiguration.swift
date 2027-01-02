import Foundation

/// Composition policy. A standalone build cannot inherit access to a signed-in
/// CLI, even when preferences are restored from a personal installation.
struct WorkspaceConfiguration: Sendable {

    #if NEVEN_STANDALONE || BRACKET_PUBLIC_CN
    static let current = Self(allowsPersonalConnections: false)
    #else
    static let current = Self(allowsPersonalConnections: true)
    #endif

    let allowsPersonalConnections: Bool
    var localJournalSourcesEnabled: Bool { allowsPersonalConnections }
    private static let localFirstKey = "neven.install.localFirst"
    static let setupHintKey = "neven.install.showSetup"
    static let confirmJournalSourceKey = "neven.install.confirmJournalSource"

    // Detect old installations before starting clipboard or diary services.
    // Legacy keys remain migration markers only. Never reactivate retired features.
    static func prepareInstallation(hasLocalData: Bool, defaults: UserDefaults = .standard) {
        if defaults.object(forKey: localFirstKey) != nil {
            // A previously local-first account with no chat schedule still
            // needs to opt in. Never replace an existing user's active plan.
            if defaults.bool(forKey: localFirstKey), defaults.object(forKey: confirmJournalSourceKey) == nil {
                defaults.set(defaults.object(forKey: "journal.wechat.dailySchedule.v1") == nil,
                             forKey: confirmJournalSourceKey)
            }
            return
        }
        let existingKeys = ["neven.connections.taskDelivery", "neven.connections.workspaceAnalysis",
                            "feishuInbox.configuration",
                            "journal.wechat.dailySchedule.v1", "journal.local.dailySchedule.v1"]
        let isNew = !hasLocalData && !existingKeys.contains { defaults.object(forKey: $0) != nil }
        if isNew {
            defaults.set(true, forKey: confirmJournalSourceKey)
            defaults.set(true, forKey: setupHintKey)
        }
        defaults.set(isNew, forKey: localFirstKey)
    }

    func allowsLegacyDefaults(_ defaults: UserDefaults) -> Bool {
        allowsPersonalConnections && !defaults.bool(forKey: Self.localFirstKey)
    }

    var clipboardCaptureByDefault: Bool { allowsLegacyDefaults(.standard) }
}
