import Foundation

/// One per-device service for content. The diary requires separate permission
/// bound to the active approval ID. Desktop task handoff uses neither.
enum CaptureModelPreferences {
    static let providerKey = "neven.captureModel.provider"
    static let approvalIDKey = "neven.captureModel.approvalID"
    static let classifyKey = "neven.captureModel.classify"
    static let extractKey = "neven.captureModel.extract"
    static let titleKey = "neven.captureModel.title"
    static let speechKey = "neven.captureModel.speech"
    static let liveSpeechApprovalKey = "neven.captureModel.liveSpeechApproval"

    static func liveSpeechConfig(in defaults: UserDefaults = .standard) -> CaptureModelConfig? {
        guard let value = activeConfig(in: defaults), value.provider == .deepSeek,
              value.baseURL == CaptureModelProvider.deepSeek.defaultBaseURL,
              let approval = value.approvalID?.uuidString,
              defaults.string(forKey: liveSpeechApprovalKey) == approval else { return nil }
        return value
    }

    static let lastIssueKey = "neven.captureModel.lastIssue"

    static var config: CaptureModelConfig? { activeConfig(in: .standard) }
    static var workspaceConfig: CaptureModelConfig? {
        guard let current = config, current.approvalID != nil else { return nil }
        return current
    }
    static var approvalID: String { workspaceConfig?.approvalID?.uuidString ?? "" }

    static func activeConfig(in defaults: UserDefaults) -> CaptureModelConfig? {
        guard let id = defaults.string(forKey: providerKey),
              let provider = CaptureModelProvider(rawValue: id),
              let current = CaptureModelService.config(for: provider, defaults: defaults),
              (current.approvalID?.uuidString ?? "") == (defaults.string(forKey: approvalIDKey) ?? "")
        else { return nil }
        return current
    }

    /// Persist only after a successful explicit activation. Publish approval
    /// last so an in-flight request can never inherit another service's consent.
    static func select(_ current: CaptureModelConfig?, resetAutomatic: Bool = true,
                       in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: approvalIDKey)
        defaults.removeObject(forKey: liveSpeechApprovalKey)
        #if os(macOS)
        if defaults === UserDefaults.standard { CaptureModelService.resetSession() }
        #endif
        if resetAutomatic {
            defaults.set(false, forKey: titleKey)
            defaults.set(false, forKey: speechKey)
        }
        defaults.removeObject(forKey: lastIssueKey)
        defaults.set(current?.provider.rawValue ?? "", forKey: providerKey)
        if let id = current?.approvalID { defaults.set(id.uuidString, forKey: approvalIDKey) }
    }

    static var classify: Bool { UserDefaults.standard.object(forKey: classifyKey) as? Bool ?? true }
    static var extract: Bool { UserDefaults.standard.object(forKey: extractKey) as? Bool ?? true }
    static var title: Bool { UserDefaults.standard.bool(forKey: titleKey) }
    static var speech: Bool { UserDefaults.standard.bool(forKey: speechKey) }
}
