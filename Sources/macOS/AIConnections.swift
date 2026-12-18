import Foundation

/// Persist the user's choice, never a path, a login, or the last app discovered.
enum AIContentService: String, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", workBuddy = "WorkBuddy"
    var id: Self { self }
    static let key = "neven.ai.contentService"
    static let journalKey = "neven.ai.journalService"

    static func selected(journal: Bool = false, in defaults: UserDefaults = .standard) -> Self? {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return nil }
        let name = defaults.string(forKey: journal ? journalKey : key) ?? Self.codex.rawValue
        return Self(rawValue: name)
    }

    static var journalName: String { selected(journal: true)?.rawValue ?? "未连接的服务" }
}

enum AITaskTarget: String, CaseIterable, Identifiable, Sendable {
    case codex, workBuddy, workBuddyApp, doubaoWork
    static let key = "neven.ai.taskTarget"
    var id: Self { self }
    var name: String {
        switch self {
        case .codex: "Codex"
        case .workBuddy, .workBuddyApp: "WorkBuddy"
        case .doubaoWork: "豆包工作"
        }
    }
    var opensDraft: Bool { self == .workBuddyApp || self == .doubaoWork }
    var label: String { opensDraft ? "\(name) · 复制并打开" : name }
    var action: String { opensDraft ? "复制并打开\(name)" : "交给 \(name)" }

    static func selected(in defaults: UserDefaults = .standard) -> Self? {
        guard WorkspaceConfiguration.current.enabled(WorkspaceConfiguration.taskConnectionKey, defaults: defaults) else { return nil }
        return Self(rawValue: defaults.string(forKey: key) ?? Self.codex.rawValue)
    }
}

struct AIInstallations: Equatable, Sendable {
    struct Command: Equatable, Sendable {
        let tool: URL
        var arguments: [String] = []
    }
    static func buddyFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/SuishouInbox/Tools/WorkBuddy/2.191.3")
    }

    var codex: URL?
    var workBuddy: URL?
    var buddyCommand: Command?
    var doubao: URL?

    var interactiveBuddy: Command? {
        guard let buddyCommand, buddyCommand.arguments.isEmpty else { return nil }
        return buddyCommand
    }

    func supports(_ service: AIContentService) -> Bool {
        service == .codex ? codex != nil : buddyCommand != nil
    }

    func supportsTask(_ target: AITaskTarget) -> Bool {
        switch target {
        case .codex: codex != nil
        case .workBuddy: buddyCommand != nil
        case .workBuddyApp: workBuddy != nil
        case .doubaoWork: doubao != nil
        }
    }

    // Only check normal install locations. No shell startup scripts, account files or CLI execution.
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
        // The optional full CLI manages login itself. The desktop runtime is
        // headless and may only be used when it already has a working session.
        let dedicated = buddyFolder(home: home)
        let full = find([dedicated] + paths, ["codebuddy"])
        var command = full.map { Command(tool: $0) }
        if command == nil, let work, let node = find(paths, ["node"]) {
            // The app's bin/codebuddy wrapper can point to a missing dist/codebuddy.
            let script = work.appendingPathComponent("Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs")
            if files.isReadableFile(atPath: script.path) { command = Command(tool: node, arguments: [script.path]) }
        }
        return Self(codex: codex, workBuddy: work, buddyCommand: command,
                    doubao: application("DoubaoWork.app", id: "com.work.pc.doubao"))
    }
}
