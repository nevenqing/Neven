import Foundation
import UserNotifications

/// The journal uses Shanghai dates. launchd and the user-selected start time
/// use the Mac clock. Convert the checkpoints once when registering the job.
enum JournalMorning {
    static let deadline = 8 * 60
    static let checkpoints = [6 * 60 + 45, 7 * 60 + 30, deadline]
    static let zone = TimeZone(identifier: "Asia/Shanghai")!

    static func materialMinute(start: Int, local: TimeZone = .current, now: Date = .now) -> Int {
        let offset = (local.secondsFromGMT(for: now) - zone.secondsFromGMT(for: now)) / 60
        return min(10, (start - offset + 1440) % 1440)
    }

    static func wakes(start: Int, prepare: Bool = false, local: TimeZone = .current, now: Date = .now) -> [Int] {
        let offset = (local.secondsFromGMT(for: now) - zone.secondsFromGMT(for: now)) / 60
        let startInShanghai = (start - offset + 1440) % 1440
        let reviews = checkpoints.filter { $0 > startInShanghai }.map { ($0 + offset + 1440) % 1440 }
        let first = (materialMinute(start: start, local: local, now: now) + offset + 1440) % 1440
        return (prepare && first != start ? [first] : []) + [start] + reviews
    }

    enum Delivery: String, Codable { case sent, unavailable, failed }

    struct Review: Codable {
        let day: String
        let minute: Int
        let missing: [String]
        let notification: Delivery?
    }

    static func message(day: String, missing: [String], retry: Date?) -> String {
        var text = day + " · " + missing.joined(separator: "、") + "待补全。"
        if let retry {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            text += "已排队，预计 " + formatter.string(from: retry) + " 重试。"
        }
        return text
    }
}

final class JournalAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = JournalAlerts()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    @MainActor
    func prepare() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = self }
        let status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert])) == true
        }
        return status == .authorized || status == .provisional
    }

    @MainActor
    func clear(day: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["journal.review." + day])
    }

    func send(day: String, body: String) async -> JournalMorning.Delivery {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return .unavailable }
        guard !Task.isCancelled else { return .failed }
        let content = UNMutableNotificationContent()
        content.title = "昨日日记尚未完成"
        content.body = body
        let request = UNNotificationRequest(identifier: "journal.review." + day, content: content, trigger: nil)
        do { try await center.add(request); return .sent }
        catch { return .failed }
    }
}
