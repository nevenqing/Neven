import Foundation

/// Reading a source, picking an AI service and sharing journal material are
/// separate decisions. Never use the old desktop agent preference as consent.
enum JournalModelAccess {
    static let key = "journal.daily.apiGrant.v1"
    static let sourcesKey = "journal.daily.sources"

    struct Grant: Codable, Equatable {
        let config: CaptureModelConfig
        let sources: String
        let firstDay: String
        var id = UUID()

        func matches(_ model: CaptureModelConfig?, selection: String?) -> Bool {
            config.approvalID != nil && model == config &&
                selection == sources && ["wechat", "feishu", "both"].contains(sources)
        }
    }

    static func active(in defaults: UserDefaults = .standard) -> Grant? {
        #if BRACKET_PUBLIC_CN
        return nil
        #else
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Grant.self, from: data),
              value.matches(CaptureModelPreferences.activeConfig(in: defaults),
                            selection: defaults.string(forKey: sourcesKey))
        else { return nil }
        return value
        #endif
    }

    // Empty means this run is local. A new grant cannot redirect a running
    // job, even after switching back to the same endpoint and model.
    @TaskLocal static var runningGrant: String?
    static func config(in defaults: UserDefaults) -> CaptureModelConfig? {
        guard let grant = active(in: defaults), runningGrant == nil || runningGrant == grant.id.uuidString else { return nil }
        return grant.config
    }
}
