import Combine
import UIKit
#if DOT_CLOUD
import CloudKit
#endif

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
    #if DOT_CLOUD
    @MainActor private static weak var privateSync: CaptureFolderSync?

    @MainActor static func installCloudUpdates(_ sync: CaptureFolderSync) {
        privateSync = sync
        sync.onCloudActivation = { UIApplication.shared.registerForRemoteNotifications() }
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if Self.privateSync?.usingCloudKit == true { application.registerForRemoteNotifications() }
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == PrivateCloud.subscriptionID,
              let sync = Self.privateSync, sync.usingCloudKit else { completion(.noData); return }
        let previous = sync.transfer.peerModified
        let reply = FetchReply(completion)
        Task { @MainActor in
            sync.syncNow()
            await sync.flushPendingChanges()
            if case .failed = sync.state { reply.send(.failed) }
            else { reply.send(sync.transfer.peerModified == previous ? .noData : .newData) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(22))
            reply.send(.noData)
        }
    }

    @MainActor private final class FetchReply {
        var callback: ((UIBackgroundFetchResult) -> Void)?
        init(_ completion: @escaping (UIBackgroundFetchResult) -> Void) { callback = completion }
        func send(_ result: UIBackgroundFetchResult) {
            let handler = callback
            callback = nil
            handler?(result)
        }
    }
    #endif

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
