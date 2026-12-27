import Combine
import SwiftUI
import UserNotifications

/// All changes, including imports and background watch deliveries, use one
/// serial reconciliation. Never clear other categories (e.g. diary failures).
@MainActor
final class TaskAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = TaskAlerts()
    nonisolated static let prefix = "task.due."
    @Published private(set) var warning: String?
    @Published private(set) var route: UUID?
    @Published var timedByDefault = UserDefaults.standard.object(forKey: "tasks.remindTimed") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(timedByDefault, forKey: "tasks.remindTimed")
            refresh()
        }
    }
    private weak var store: CaptureStore?
    private weak var sync: CaptureFolderSync?
    private var subscriptions = Set<AnyCancellable>()
    private var running = false
    private var dirty = false
    private var active = false
    private var last: [TaskAlertPlan]?
    private var forceCheck = false
    private var retryAfter = Date.distantPast

    func start(_ store: CaptureStore, _ sync: CaptureFolderSync) {
        guard self.store == nil, Bundle.main.bundleIdentifier != nil else { return }
        self.store = store
        self.sync = sync
        UNUserNotificationCenter.current().delegate = self
        store.$records.dropFirst().sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        sync.$confirmedPhoneAlerts.dropFirst().sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        refresh(force: true)
    }

    func foreground(_ value: Bool) {
        active = value
        if value { refresh(force: true) }
    }

    func consumeRoute() {
        // @Published notifies before assignment. Clear the consumed event after that assignment.
        Task { self.route = nil }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier.hasPrefix(Self.prefix) ? [.sound, .banner, .list] : [.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void) {
        let key = response.notification.request.identifier
        if key.hasPrefix(Self.prefix), let id = UUID(uuidString: String(key.dropFirst(Self.prefix.count))) {
            Task { @MainActor in self.route = id }
        }
        completionHandler()
    }

    func refresh(force: Bool = false) {
        dirty = true
        forceCheck = forceCheck || force
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            while dirty {
                try? await Task.sleep(for: .milliseconds(150))
                guard let store, let sync else { return }
                dirty = false
                guard store.folderSyncDocument != nil else { continue }
                let records = store.records, confirmed = sync.confirmedPhoneAlerts, enabled = timedByDefault
                let plans = await Task.detached(priority: .utility) {
                    TaskAlertPlan.upcoming(records, timedByDefault: enabled, now: .now, phone: confirmed)
                }.value
                guard !dirty, forceCheck || plans != last || Date() >= retryAfter else { continue }
                forceCheck = false
                await reconcile(plans, sync: sync)
            }
        }
    }

    private func reconcile(_ plans: [TaskAlertPlan], sync: CaptureFolderSync) async {
        let center = UNUserNotificationCenter.current()
        var allowed = false
        var message: String?
        if !plans.isEmpty {
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && active && !dirty {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            allowed = status == .authorized || status == .provisional
            if !allowed { message = "任务已保存。请在系统设置中允许通知，才能收到提醒。" }
        }
        let pending = await center.pendingNotificationRequests()
        guard !dirty else { forceCheck = true; return }
        let ours = pending.filter { $0.identifier.hasPrefix(Self.prefix) }
        let slots = max(0, 60 - (pending.count - ours.count))
        let wanted = allowed ? Array(plans.prefix(slots)) : []
        if allowed && wanted.count < plans.count { message = "已安排最近 \(wanted.count) 个提醒，打开应用时会继续补充。" }
        let existing = Dictionary(uniqueKeysWithValues: ours.map { ($0.identifier, $0) })
        let ids = Set(wanted.map { Self.prefix + $0.id.uuidString })
        let obsolete = existing.keys.filter { !ids.contains($0) }
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
        var accepted = [UUID: Date]()
        for item in wanted {
            guard !dirty else { forceCheck = true; return }
            guard item.fire > Date() else { continue }
            let key = Self.prefix + item.id.uuidString
            if let request = existing[key], request.content.body == item.title, request.content.title == item.detail,
               request.content.userInfo["fire"] as? Double == item.fire.timeIntervalSince1970 {
                accepted[item.id] = item.fire
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = item.detail
            content.body = item.title
            content.sound = .default
            content.userInfo = ["fire": item.fire.timeIntervalSince1970]
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let date = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: item.fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
                accepted[item.id] = item.fire
            } catch {
                center.removePendingNotificationRequests(withIdentifiers: [key])
                message = "部分提醒未能安排，将在下次打开应用时重试。"
            }
        }
        #if os(iOS)
        sync.confirmPhoneAlerts(accepted)
        #endif
        if warning != message { warning = message }
        last = plans
        retryAfter = message == nil ? .distantFuture : Date().addingTimeInterval(300)
    }
}

struct TaskAlertNotice: View {
    @ObservedObject private var alerts = TaskAlerts.shared
    @State private var dismissed: String?

    var body: some View {
        if let message = alerts.warning, message != dismissed {
            HStack {
                NevenActionIcon.bell.image(16)
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Button("知道了") { dismissed = message }.font(.caption).buttonStyle(.plain)
            }.foregroundStyle(.secondary).padding(.vertical, 8)
        }
    }
}

struct TaskReminderRow: View {
    let precision: CaptureDeadlinePrecision
    @Binding var minutes: Int?
    @ObservedObject private var alerts = TaskAlerts.shared

    private var dueLabel: String {
        precision == .time ? "准时" : String(format: "当天 %02d:00", TaskAlertPlan.hour(precision))
    }
    private var label: String {
        guard let minutes else { return precision == .time && alerts.timedByDefault ? dueLabel : "不提醒" }
        if minutes < 0 { return "不提醒" }
        return minutes == 0 ? dueLabel : "提前 \(minutes) 分钟"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                NevenActionIcon.bell.label("提醒")
                Spacer()
                Menu {
                    Button("默认") { minutes = nil }
                    Button("不提醒") { minutes = -1 }
                    Button(dueLabel) { minutes = 0 }
                    if precision == .time {
                        ForEach([5, 10, 15, 30, 60], id: \.self) { amount in
                            Button("提前 \(amount) 分钟") { minutes = amount }
                        }
                    }
                    Divider()
                    Toggle("本机有具体时间时默认提醒", isOn: $alerts.timedByDefault)
                } label: { Text(label) }
                .fixedSize().accessibilityLabel("任务提醒，" + label)
            }
            #if os(iOS)
            .frame(minHeight: 48)
            #else
            .font(.system(size: 12, weight: .medium)).frame(minHeight: 28)
            #endif
            if let warning = alerts.warning { Text(warning).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .onChange(of: precision) { _, value in
            if value != .time && (minutes ?? -1) > 0 { minutes = nil }
        }
    }
}
