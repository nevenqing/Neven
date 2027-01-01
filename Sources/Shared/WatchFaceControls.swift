import SwiftUI

enum WatchFacePalette {
    static let idle = Color(red: 0.16, green: 0.17, blue: 0.19)
    static let active = Color(red: 0.25, green: 0.40, blue: 0.92)
    static let glow = Color(red: 0.58, green: 0.68, blue: 1)
    static let paused = Color(red: 1, green: 0.75, blue: 0.32)
}

enum WatchFaceAction: String, CaseIterable, Identifiable {
    case day, quick, home
    var id: String { rawValue }
    // The shipped modular face and previously installed faces persist this kind.
    #if BRACKET_PUBLIC_CN
    var kind: String { PublicEdition.phone + ".face." + rawValue }
    #else
    var kind: String { self == .home ? "suishou.watch.review" : "suishou.watch." + rawValue }
    #endif
    var title: String {
        switch self {
        case .day: "全天记录"
        case .quick: "记一条"
        case .home: "括号清单"
        }
    }

    var hint: String {
        switch self {
        case .day: "确认开启，或查看、暂停和结束全天录音。"
        case .quick: "点一下开始速记。全天录音时单独标记这一段。"
        case .home: "打开手表应用，自行选择录音方式。"
        }
    }
}

// Watch faces render in a different process. Use named catalog masks in place
// of runtime UIImages, including while a timeline is cached or tinted.
enum WatchFaceMask: String, CaseIterable {
    case day = "BracketDayWave"
    case pause = "BracketDayPause"
    case quick = "BracketQuickMic"

    var source: NevenActionIcon {
        switch self {
        case .day: .dayWave
        case .pause: .dayPause
        case .quick: .microphone
        }
    }
}

/// The same silhouettes appear in the face gallery, the guide and the recording controls.
struct WatchFaceGlyph: View {
    let action: WatchFaceAction
    let size: Int
    var paused = false

    private func mask(_ asset: WatchFaceMask) -> some View {
        Image(asset.rawValue).renderingMode(.template).resizable().scaledToFit().unredacted()
    }

    var body: some View {
        let side = CGFloat(size)
        Group {
            switch action {
            case .day, .quick:
                mask(paused ? .pause : (action == .day ? .day : .quick))
            case .home:
                #if os(watchOS)
                Image("BracketMonogram").resizable().scaledToFit().unredacted()
                #else
                BrandMark()
                #endif
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

#if os(watchOS)
import Security
import WidgetKit

struct WatchFaceStatus: Codable, Equatable {
    enum Day: String, Codable { case idle, active, paused }
    var day = Day.idle
    var quick = false
    var date = Date()
    // Recorded audio seconds at the checkpoint. Older widgets stored flags only.
    var dayElapsed: TimeInterval?
    // A mark can start long after the day checkpoint. Its clock is independent.
    var quickAnchor: Date?
    var quickPaused: Bool?
    var hasQuick: Bool { quick || quickPaused == true }
    var expiresAt: Date { date.addingTimeInterval(1800) }

    var quickTimer: ClosedRange<Date>? {
        guard quick, quickPaused != true, let quickAnchor, quickAnchor < expiresAt else { return nil }
        return quickAnchor...expiresAt
    }

    var dayTimer: ClosedRange<Date>? {
        guard day == .active, let dayElapsed, dayElapsed.isFinite, dayElapsed >= 0 else { return nil }
        // Anchor to audio duration, excluding time spent paused. The system ticks
        // this interval without requiring per-second timeline reloads.
        return date.addingTimeInterval(-dayElapsed)...expiresAt
    }

    // Marking a clip reloads just the quick complication. Keep the day
    // checkpoint until its own renewal so frequent marks cannot defer it.
    func updatingQuick(from next: Self) -> Self {
        var copy = self
        copy.quick = next.quick
        copy.quickAnchor = next.quickAnchor
        copy.quickPaused = next.quickPaused
        return copy
    }

    func valid(at now: Date) -> Self {
        // Don't leave a crashed recording looking live on the face indefinitely.
        return now >= expiresAt ? Self(date: date) : self
    }
}

// A dedicated local access group shares display state and a per-install
// launch token. No spoken text, audio or model credentials reach the extension.
enum WatchFaceBridge {
    private static func query(_ account: String) -> [CFString: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "WatchFaceAccessGroup") as? String,
              !group.isEmpty else { return nil }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: "bracket.face.v1",
                kSecAttrAccessGroup: group, kSecAttrAccount: account]
    }

    private static func read(_ account: String) -> Data? {
        guard var q = query(account) else { return nil }
        q[kSecReturnData] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    @discardableResult private static func write(_ data: Data, account: String, replace: Bool) -> Bool {
        guard var q = query(account) else { return false }
        if replace {
            let result = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
            if result != errSecItemNotFound { return result == errSecSuccess }
        }
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        q[kSecValueData] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func readStatus() -> WatchFaceStatus {
        guard let data = read("state"), let value = try? JSONDecoder().decode(WatchFaceStatus.self, from: data)
        else { return WatchFaceStatus() }
        return value
    }

    private static let queue = DispatchQueue(label: "bracket.watch.complications", qos: .utility)
    static func update(_ status: WatchFaceStatus) {
        queue.async {
            let prior = readStatus()
            let day = prior.day != status.day
            let quick = prior.quick != status.quick || prior.quickPaused != status.quickPaused
            let renew = (status.day != .idle || status.hasQuick) && status.date.timeIntervalSince(prior.date) >= 1200
            let checkpoint = !day && !renew && status.day == .active ? prior.updatingQuick(from: status) : status
            guard day || quick || renew, let data = try? JSONEncoder().encode(checkpoint),
                  write(data, account: "state", replace: true) else { return }
            if day || renew { WidgetCenter.shared.reloadTimelines(ofKind: WatchFaceAction.day.kind) }
            if quick || renew { WidgetCenter.shared.reloadTimelines(ofKind: WatchFaceAction.quick.kind) }
        }
    }

    static func link(for action: WatchFaceAction) -> URL? {
        guard action != .home else { return nil }
        #if BRACKET_PUBLIC_CN
        let base = PublicEdition.watchScheme + "://face/" + action.rawValue
        #else
        let base = "dotlist-watch://face/" + action.rawValue
        #endif
        guard action == .quick else { return URL(string: base) }
        if read("launch") == nil {
            write(Data(UUID().uuidString.utf8), account: "launch", replace: false)
        }
        guard let data = read("launch"), let key = String(data: data, encoding: .utf8) else { return nil }
        return URL(string: base + "/" + key)
    }

    static func resolve(_ url: URL) -> WatchFaceAction? {
        #if BRACKET_PUBLIC_CN
        let scheme = PublicEdition.watchScheme
        #else
        let scheme = "dotlist-watch"
        #endif
        guard url.scheme == scheme, url.host == "face", url.pathComponents.count >= 2,
              let action = WatchFaceAction(rawValue: url.pathComponents[1]), action != .home else { return nil }
        if action == .quick {
            guard url.pathComponents.count == 3, let key = read("launch"),
                  key == Data(url.lastPathComponent.utf8) else { return nil }
        }
        return action
    }
}
#endif
