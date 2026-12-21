import AppKit
import Foundation
import Security

private let applicationID = "com.neven.suishouinbox"

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

private func runningApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: applicationID)
        .filter { !$0.isTerminated }
}

// LaunchServices can still report the quitting process, or already have
// relaunched the replacement. A path and bundle ID alone cannot distinguish
// these two versions at the same URL. Match the running code to this build.
private func matchesBuild(_ instance: NSRunningApplication, at target: URL) -> Bool {
    guard instance.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target else { return false }
    let flags = SecCSFlags()
    var installed: SecStaticCode?
    var details: CFDictionary?
    var live: SecCode?
    var requirement: SecRequirement?
    let attributes = [kSecGuestAttributePid as String: instance.processIdentifier] as CFDictionary
    guard SecStaticCodeCreateWithPath(target as CFURL, flags, &installed) == errSecSuccess, let installed,
          SecCodeCopySigningInformation(installed, flags, &details) == errSecSuccess,
          let digest = (details as? [String: Any])?[kSecCodeInfoUnique as String] as? Data, !digest.isEmpty,
          SecCodeCopyGuestWithAttributes(nil, attributes, flags, &live) == errSecSuccess, let live else { return false }
    let hash = digest.map { String(format: "%02x", $0) }.joined()
    let rule = "cdhash H\"\(hash)\""
    guard SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
          let requirement else { return false }
    return SecCodeCheckValidity(live, flags, requirement) == errSecSuccess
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
            var quiet = 0
            for _ in 0..<40 {
                quiet = instances.allSatisfy(\.isTerminated) && runningApps().isEmpty ? quiet + 1 : 0
                if quiet >= 3 { return }
                try? await Task.sleep(for: .milliseconds(200))
            }
            fail("The old app did not quit within eight seconds.")

        case "open":
            guard arguments.count == 2, let path = arguments.last else { fail("Expected an application path.") }
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            guard let expectedBundle = Bundle(url: target), expectedBundle.bundleIdentifier == applicationID,
                  let version = expectedBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
                fail("The selected bundle is not Dot清单.")
            }
            for _ in 0..<20 {
                let running = runningApps()
                if running.isEmpty || (running.count == 1 && matchesBuild(running[0], at: target)) { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            let existing = runningApps()
            guard existing.isEmpty || (existing.count == 1 && matchesBuild(existing[0], at: target)) else {
                fail("Another build is still running. The replacement cannot be verified.")
            }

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
                        guard matchesBuild(launched, at: target) else {
                            fail("Running app does not match the installed signature.")
                        }
                        print("Launched Dot清单 \(version) (pid \(launched.processIdentifier))")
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
