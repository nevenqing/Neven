#if BRACKET_PUBLIC_CN
import Foundation
#if os(macOS)
import Security
#endif

/// The public and personal apps can coexist on one device and one Apple Account.
/// Do not recover missing configuration by falling back to a personal identifier.
enum PublicEdition {
    static let base = "com.neven.bracketlist"
    static let phone = base + ".mobile"
    static let cloudContainer = "iCloud." + base

    // In particular, a locally ad-hoc signed Mac preview must never construct a
    // CKContainer. Only a provisioned public build can use the dedicated store.
    static let supportsCloud: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let key = "com.apple.developer.icloud-container-identifiers" as CFString
        return (SecTaskCopyValueForEntitlement(task, key, nil) as? [String]) == [cloudContainer]
        #elseif os(iOS) && !targetEnvironment(simulator)
        return Bundle.main.bundleIdentifier == phone
        #else
        return false
        #endif
    }()
    static let captureGroup = "group." + phone + ".capture"
    static let phoneScheme = "bracketlist"
    static let watchScheme = "bracketlist-watch"
    static let macScheme = "bracketlist-mac"
    static let folder = "BracketList"
    static let linkPreviewsKey = "bracket.public.allowLinkPreviews"
    static let externalAI = Bundle.main.object(forInfoDictionaryKey: "BracketExternalAI") as? Bool == true
    static let modelService = base + ".capture-model.v1"
}
#endif
