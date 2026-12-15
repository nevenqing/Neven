import AppKit
import Foundation

private let applicationID = "com.neven.suishouinbox"

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

private func runningApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: applicationID)
        .filter { !$0.isTerminated }
}

@main
struct LocalAppControl {
    @MainActor
    static func main() async {
        let arguments = CommandLine.arguments.dropFirst()
        guard let action = arguments.first else { fail("Expected quit or open.") }

        switch action {
        case "quit":
            let instances = runningApps()
            for instance in instances {
                guard instance.terminate() else { fail("Could not request the running app to quit.") }
            }
            for _ in 0..<40 {
                if instances.allSatisfy(\.isTerminated) { return }
                try? await Task.sleep(for: .milliseconds(200))
            }
            fail("The old app did not quit within eight seconds.")

        case "open":
            guard arguments.count == 2, let path = arguments.last else { fail("Expected an application path.") }
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            guard let expectedBundle = Bundle(url: target), expectedBundle.bundleIdentifier == applicationID,
                  let version = expectedBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
                fail("The selected bundle is not Neven.")
            }
            guard runningApps().isEmpty else { fail("An existing process is still open.") }

            do {
                let settings = NSWorkspace.OpenConfiguration()
                settings.activates = true
                let launched = try await NSWorkspace.shared.openApplication(at: target, configuration: settings)
                guard launched.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target else {
                    fail("macOS opened a different application copy.")
                }
                for _ in 0..<40 {
                    if launched.isTerminated { fail("The new process exited during launch.") }
                    if launched.isFinishedLaunching {
                        print("Launched Neven \(version) (pid \(launched.processIdentifier))")
                        return
                    }
                    try await Task.sleep(for: .milliseconds(200))
                }
                fail("Couldn't confirm that the new app finished launching.")
            } catch {
                fail("Could not launch the local app: \(error.localizedDescription)")
            }

        default:
            fail("Expected quit or open.")
        }
    }
}
