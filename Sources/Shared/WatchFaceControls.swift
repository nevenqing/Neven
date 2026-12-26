import SwiftUI

enum WatchFaceAction: String, CaseIterable, Identifiable {
    case day, quick, review, home
    var id: String { rawValue }
    var kind: String { self == .home ? "suishou.watch.record" : "suishou.watch." + rawValue }
    var title: String {
        switch self {
        case .day: "全天记录"
        case .quick: "记一条"
        case .review: "今日回顾"
        case .home: "括号清单 录音"
        }
    }

    var hint: String {
        switch self {
        case .day: "确认开启，或查看、暂停和结束全天录音。"
        case .quick: "点一下开始速记。全天录音时单独标记这一段。"
        case .review: "查看今天的手表速记和全天录音时长。"
        case .home: "打开括号清单，选择录音方式或回顾今天。"
        }
    }
}

/// The same silhouettes appear in the face gallery, the guide and the recording controls.
struct WatchFaceGlyph: View {
    let action: WatchFaceAction
    let size: Int
    var paused = false
    var count: Int? = nil
    var body: some View {
        let side = CGFloat(size)
        Group {
            switch action {
            case .day:
                (paused ? NevenActionIcon.dayPause : .dayWave).image(size).unredacted()
            case .quick:
                NevenActionIcon.microphone.image(size).unredacted()
            case .review:
                ZStack {
                    Path(BrandMarkArt.path(in: CGRect(x: 0, y: 0, width: side, height: side))).fill()
                    if let count {
                        Text(count > 99 ? "99+" : String(count))
                            .font(.system(size: side * (count > 99 ? 0.31 : count > 9 ? 0.4 : 0.5),
                                          weight: .semibold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                            .frame(width: side * 0.58)
                    } else {
                        Path(BrandMarkArt.path(in: CGRect(x: 0, y: 0, width: side, height: side), brush: true)).fill()
                    }
                }
            case .home:
                Image("BracketMonogram").resizable().scaledToFit()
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
    var count: Int?
    var date = Date()

    func valid(at now: Date) -> Self {
        var copy = self
        if !Calendar.current.isDate(date, inSameDayAs: now) { copy.count = nil }
        // Don't leave a crashed recording looking live on the face indefinitely.
        if now.timeIntervalSince(date) > 1800 { copy.quick = false; copy.day = .idle }
        return copy
    }
}

// A dedicated local access group shares only display flags, count and a per-install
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
            let quick = prior.quick != status.quick
            let count = prior.count != status.count || !Calendar.current.isDate(prior.date, inSameDayAs: status.date)
            let renew = (status.day != .idle || status.quick) && status.date.timeIntervalSince(prior.date) >= 1200
            guard day || quick || count || renew, let data = try? JSONEncoder().encode(status),
                  write(data, account: "state", replace: true) else { return }
            if day || renew { WidgetCenter.shared.reloadTimelines(ofKind: WatchFaceAction.day.kind) }
            if quick || renew { WidgetCenter.shared.reloadTimelines(ofKind: WatchFaceAction.quick.kind) }
            if count { WidgetCenter.shared.reloadTimelines(ofKind: WatchFaceAction.review.kind) }
        }
    }

    static func link(for action: WatchFaceAction) -> URL? {
        guard action != .home else { return nil }
        let base = "suishou-watch://face/" + action.rawValue
        guard action == .quick else { return URL(string: base) }
        if read("launch") == nil {
            write(Data(UUID().uuidString.utf8), account: "launch", replace: false)
        }
        guard let data = read("launch"), let key = String(data: data, encoding: .utf8) else { return nil }
        return URL(string: base + "/" + key)
    }

    static func resolve(_ url: URL) -> WatchFaceAction? {
        guard url.scheme == "suishou-watch", url.host == "face", url.pathComponents.count >= 2,
              let action = WatchFaceAction(rawValue: url.pathComponents[1]), action != .home else { return nil }
        if action == .quick {
            guard url.pathComponents.count == 3, let key = read("launch"),
                  key == Data(url.lastPathComponent.utf8) else { return nil }
        }
        return action
    }
}
#endif
