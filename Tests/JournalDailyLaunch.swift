import Foundation

// Standalone test. The injected runner never connects to launchd or the user's LaunchAgents.
@main
struct JournalDailyLaunchTest {
    final class FakeLaunchd {
        var path: String?
        var calls: [String] = []
        var denyBootstrap = false
        var silentlyIgnore = false
        func run(_ args: [String]) throws -> (Int32, String) {
            calls.append(args[0])
            switch args[0] {
            case "print": return path.map { (0, "service = {\n\tpath = " + $0 + "\n}") } ?? (113, "not found")
            case "bootout": path = nil
            case "bootstrap":
                if denyBootstrap { return (5, "") }
                if silentlyIgnore { return (0, "") }
                path = args[2]
            default: preconditionFailure()
            }
            return (0, "")
        }
    }

    @MainActor
    static func main() async throws {
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        precondition(WeChatJournalLaunchAgent.forCurrentBundle() == nil)
        precondition(JournalMorning.wakes(start: 405) == [405, 450, 480])
        precondition(JournalMorning.wakes(start: 449) == [449, 450, 480])
        precondition(JournalMorning.wakes(start: 480) == [480])
        precondition(JournalMorning.wakes(start: 30, prepare: true) == [10, 30, 405, 450, 480])
        precondition(JournalMorning.wakes(start: 10, prepare: true) == [10, 405, 450, 480])
        precondition(JournalMorning.wakes(start: 5, prepare: true) == [5, 405, 450, 480])
        precondition(JournalMorning.wakes(start: 990, prepare: true, local: TimeZone(secondsFromGMT: 0)!) ==
                     [970, 990, 1365, 1410, 0], "北京时间跨到当地前一天，仍须先准备再生成")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("括号清单.app")
        let helper = app.appendingPathComponent("Contents/Helpers/journal-daily-open")
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: helper.path, contents: Data(), attributes: [.posixPermissions: 0o700]) else { fatalError() }
        let directory = root.appendingPathComponent("测试 LaunchAgents")
        let fake = FakeLaunchd()
        let agent = WeChatJournalLaunchAgent(app: app, directory: directory, uid: 501, command: fake.run)
        try await agent.reconcile(enabled: true)
        let file = URL(fileURLWithPath: fake.path!)
        let data = try Data(contentsOf: file)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        precondition(plist["ProgramArguments"] as? [String] == [helper.path])
        precondition(plist["StartCalendarInterval"] as? [String: Int] == ["Hour": 8, "Minute": 0])
        precondition(plist["RunAtLoad"] as? Bool == true && plist["KeepAlive"] == nil)
        try await agent.reconcile(enabled: true)
        precondition(fake.calls.filter { $0 == "bootstrap" }.count == 1)
        try await agent.reconcile(enabled: true, minuteOfDay: 10 * 60 + 15)
        let changed = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        precondition(changed["StartCalendarInterval"] as? [String: Int] == ["Hour": 10, "Minute": 15])
        precondition(fake.calls.filter { $0 == "bootstrap" }.count == 2)
        // Migrate the single wake dictionary in place; a second launch is idempotent.
        try await agent.reconcile(enabled: true, minuteOfDay: 30)
        let upgraded = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        precondition(upgraded["StartCalendarInterval"] as? [[String: Int]] == [
            ["Hour": 0, "Minute": 30], ["Hour": 6, "Minute": 45],
            ["Hour": 7, "Minute": 30], ["Hour": 8, "Minute": 0]])
        try await agent.reconcile(enabled: true, minuteOfDay: 30)
        precondition(fake.calls.filter { $0 == "bootstrap" }.count == 3)
        try await agent.reconcile(enabled: true, minuteOfDay: 30, prepare: true)
        try await agent.reconcile(enabled: true, minuteOfDay: 30, prepare: true)
        let preparing = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        precondition(preparing["StartCalendarInterval"] as? [[String: Int]] == [
            ["Hour": 0, "Minute": 10], ["Hour": 0, "Minute": 30], ["Hour": 6, "Minute": 45],
            ["Hour": 7, "Minute": 30], ["Hour": 8, "Minute": 0]])
        precondition(fake.calls.filter { $0 == "bootstrap" }.count == 4)
        try await agent.reconcile(enabled: true, minuteOfDay: 30, prepare: false)
        let restored = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        precondition(restored["StartCalendarInterval"] as? [[String: Int]] == upgraded["StartCalendarInterval"] as? [[String: Int]])
        try await agent.reconcile(enabled: false)
        precondition(fake.path == nil && !fm.fileExists(atPath: file.path))
        fake.denyBootstrap = true
        do {
            try await agent.reconcile(enabled: true)
            preconditionFailure("supressed registration error")
        } catch { precondition(error.localizedDescription.contains("未能启用")) }
        fake.denyBootstrap = false
        try await agent.reconcile(enabled: true)
        precondition(fake.path == file.path)
        fake.path = "/other/agent.plist"
        do {
            try await agent.reconcile(enabled: false)
            preconditionFailure("removed foreign job")
        } catch { precondition(fake.path == "/other/agent.plist" && fm.fileExists(atPath: file.path)) }
        let suite = "LocalLaunch." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: defaults)
        let mock = FakeLaunchd()
        mock.silentlyIgnore = true
        let personal = WeChatJournalLaunchAgent(app: app, directory: root.appendingPathComponent("LocalLaunch"),
                                                uid: 501, command: mock.run)
        let store = WeChatJournalStore(directory: root.appendingPathComponent("local-journal"))
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, launchAgent: personal,
                                             localJournalSourcesEnabled: true)
        schedule.setStartMinute(480)
        schedule.setEnabled(true)
        precondition(schedule.sources == .local && !schedule.backgroundRegistered)
        for _ in 0..<100 where schedule.wakeError.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!schedule.wakeError.isEmpty && !schedule.backgroundRegistered)
        mock.silentlyIgnore = false
        schedule.refreshBackgroundLaunch()
        for _ in 0..<100 where !schedule.backgroundRegistered { try await Task.sleep(for: .milliseconds(10)) }
        precondition(schedule.backgroundRegistered && schedule.wakeError.isEmpty)
        let registeredPath = mock.path!
        schedule.setEnabled(false)
        precondition(!schedule.backgroundRegistered)
        for _ in 0..<100 where fm.fileExists(atPath: registeredPath) {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!fm.fileExists(atPath: registeredPath))
        print("PASS daily wake, idempotency, cancellation, error recovery, foreign job and test isolation")
    }
}
