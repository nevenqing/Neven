import Foundation

/// Device-local consent. These keys never affect workspace chat, diary sources or task handoff.
enum CaptureModelPreferences {
    static let providerKey = "neven.captureModel.provider"
    static let classifyKey = "neven.captureModel.classify"
    static let extractKey = "neven.captureModel.extract"
    static let titleKey = "neven.captureModel.title"
    static let speechKey = "neven.captureModel.speech"
    static let lastIssueKey = "neven.captureModel.lastIssue"

    static var config: CaptureModelConfig? {
        guard let id = UserDefaults.standard.string(forKey: providerKey),
              let provider = CaptureModelProvider(rawValue: id) else { return nil }
        return CaptureModelService.config(for: provider)
    }

    static var classify: Bool { UserDefaults.standard.object(forKey: classifyKey) as? Bool ?? true }
    static var extract: Bool { UserDefaults.standard.object(forKey: extractKey) as? Bool ?? true }
    static var title: Bool { UserDefaults.standard.bool(forKey: titleKey) }
    static var speech: Bool { UserDefaults.standard.bool(forKey: speechKey) }
}
