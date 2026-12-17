import Combine
import UIKit

@MainActor
final class PhoneEntryCommands: ObservableObject {
    static let shared = PhoneEntryCommands()

    enum Target {
        case entry(InboxSmartFilter)
        case voice
    }

    struct Request: Identifiable {
        let id = UUID()
        let target: Target
        let issued = Date()
    }

    @Published var pending: Request?
    @Published var result: String?

    // Home Screen actions only open editors. They never read the pasteboard,
    // start recording or inherit the last list's topic or deadline.
    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let bundle = Bundle.main.bundleIdentifier else { return false }
        let filter: InboxSmartFilter
        switch item.type {
        case bundle + ".addNote": filter = .ideaUnsorted
        case bundle + ".addTask": filter = .taskAll
        case bundle + ".addBookmark": filter = .collectionUnsorted
        default: return false
        }
        pending = Request(target: .entry(filter))
        return true
    }
}

final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = PhoneEntrySceneDelegate.self
        return configuration
    }
}

final class PhoneEntrySceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem {
            _ = PhoneEntryCommands.shared.handle(item)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(PhoneEntryCommands.shared.handle(shortcutItem))
    }
}
