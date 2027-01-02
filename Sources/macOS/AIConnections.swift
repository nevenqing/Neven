import Foundation

/// Only inspect installed clients for the user-authorized local connector.
/// Never start a client, inspect conversations or request access here.
struct AIInstallations: Equatable, Sendable {
    var codex: URL?
    var workBuddy: URL?

    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     applications: [URL]? = nil, bins: [URL]? = nil) -> Self {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return Self() }
        let files = FileManager.default
        let apps = applications ?? [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        let paths = bins ?? [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"),
                             home.appendingPathComponent(".local/bin"), home.appendingPathComponent(".npm-global/bin"),
                             home.appendingPathComponent(".volta/bin")]
        func find(_ bases: [URL], _ names: [String]) -> URL? {
            for name in names {
                for base in bases {
                    let path = base.appendingPathComponent(name)
                    var dir: ObjCBool = false
                    if files.fileExists(atPath: path.path, isDirectory: &dir), !dir.boolValue,
                       files.isExecutableFile(atPath: path.path) { return path }
                }
            }
            return nil
        }
        func application(_ name: String, id: String) -> URL? {
            for base in apps {
                let url = base.appendingPathComponent(name)
                if let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
                   let path = bundle.executableURL?.path, files.isExecutableFile(atPath: path) { return url }
            }
            return nil
        }
        let codex = find(apps, ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                               "Codex.app/Contents/Resources/codex"]) ?? find(paths, ["codex"])
        let work = application("WorkBuddy.app", id: "com.tencent.workbuddy.mac")
        return Self(codex: codex, workBuddy: work)
    }
}
