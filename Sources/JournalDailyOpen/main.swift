import AppKit

// launchd runs this short-lived helper only in the signed-in user's GUI session.
@main
struct JournalDailyOpen {
    @MainActor
    static func main() async {
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let target = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundleID = "com.neven.suishouinbox"
        guard target.pathExtension == "app", Bundle(url: target)?.bundleIdentifier == bundleID,
              UserDefaults(suiteName: bundleID)?.data(forKey: "journal.wechat.dailySchedule.v1") != nil else { return }
        // Opening an already-running app can trigger its reopen delegate or hide a visible window.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).allSatisfy(\.isTerminated) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        do {
            let running = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
            guard running.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target.standardizedFileURL else { exit(1) }
        } catch { exit(1) }
    }
}
