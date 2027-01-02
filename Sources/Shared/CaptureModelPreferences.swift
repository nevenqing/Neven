import Foundation

/// One per-device service for content. The diary requires separate permission
/// bound to the active approval ID. Audio has its own per-connection consent.
enum CaptureModelPreferences {
    static let providerKey = "neven.captureModel.provider"
    static let approvalIDKey = "neven.captureModel.approvalID"
    static let classifyKey = "neven.captureModel.classify"
    static let extractKey = "neven.captureModel.extract"
    static let titleKey = "neven.captureModel.title"
    static let speechKey = "neven.captureModel.speech"
    static let liveSpeechApprovalKey = "neven.captureModel.liveSpeechApproval"
    static let daySpeechApprovalKey = "neven.captureModel.daySpeechApproval"

    // A foreground preview grant never permits uploading a complete segment.
    // Bind the new grant to both this connection and its start time so switching
    // accounts or enabling it with an offline backlog cannot send older speech.
    private struct DayGrant: Codable {
        let approval: UUID
        let since: Date
    }

    static func enableDaySpeech(for config: CaptureModelConfig, now: Date = .now,
                                in defaults: UserDefaults = .standard) {
        guard config.provider == .deepSeek, let id = config.approvalID,
              config == activeConfig(in: defaults),
              let data = try? JSONEncoder().encode(DayGrant(approval: id, since: now)) else { return }
        defaults.set(data, forKey: daySpeechApprovalKey)
    }

    static func daySpeechConfig(startedAt: Date = .now, in defaults: UserDefaults = .standard) -> CaptureModelConfig? {
        guard let data = defaults.data(forKey: daySpeechApprovalKey),
              let grant = try? JSONDecoder().decode(DayGrant.self, from: data),
              startedAt >= grant.since, startedAt <= Date(),
              let value = activeConfig(in: defaults), value.provider == .deepSeek,
              value.baseURL == CaptureModelProvider.deepSeek.defaultBaseURL,
              value.approvalID == grant.approval else { return nil }
        return value
    }

    static func liveSpeechConfig(in defaults: UserDefaults = .standard) -> CaptureModelConfig? {
        if let full = daySpeechConfig(in: defaults) { return full }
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
        defaults.removeObject(forKey: daySpeechApprovalKey)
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
    #if BRACKET_PUBLIC_CN
    // A manual API connection never grants background access to new captures.
    static let title = false
    static let speech = false
    #else
    static var title: Bool { UserDefaults.standard.bool(forKey: titleKey) }
    static var speech: Bool { UserDefaults.standard.bool(forKey: speechKey) }
    #endif
}
