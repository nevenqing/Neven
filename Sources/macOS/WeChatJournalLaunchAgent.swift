import Foundation

actor WeChatJournalLaunchAgent {
    static let bundleID = "com.neven.suishouinbox"
    static let label = bundleID + ".journal.daily"
    static let installedPathKey = "suishou.installedApplicationPath"
    static let defaultMinuteOfDay = 8 * 60
    private let app: URL
    private let file: URL
    private let domain: String
    private let command: ([String]) throws -> (Int32, String)

    static func forCurrentBundle() -> WeChatJournalLaunchAgent? {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == bundleID,
              bundle.infoDictionary?["CFBundleExecutable"] as? String == "SuishouInbox",
              bundle.bundleURL.pathExtension == "app" else { return nil }
        let app = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser
        let registered = UserDefaults.standard.string(forKey: installedPathKey)
        let choices = registered.map { [URL(fileURLWithPath: $0)] } ?? [
            URL(fileURLWithPath: "/Applications/括号清单.app"), home.appendingPathComponent("Applications/括号清单.app"),
            URL(fileURLWithPath: "/Applications/Neven.app"), home.appendingPathComponent("Applications/Neven.app"),
            URL(fileURLWithPath: "/Applications/随手记.app"), home.appendingPathComponent("Applications/随手记.app")
        ]
        guard choices.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == app.path }) else { return nil }
        return WeChatJournalLaunchAgent(app: app, directory: home.appendingPathComponent("Library/LaunchAgents"),
                                        uid: getuid(), command: launchctl)
    }

    init(app: URL, directory: URL, uid: uid_t,
         command: @escaping ([String]) throws -> (Int32, String)) {
        self.app = app
        self.file = directory.appendingPathComponent(Self.label + ".plist")
        self.domain = "gui/\(uid)"
        self.command = command
    }

    private struct CalendarTime: Codable, Equatable {
        let Hour: Int
        let Minute: Int
    }

    // Previous releases wrote a single dictionary. Continue to recognize our
    // installed job when upgrading, including when disabling the schedule.
    private struct CalendarTimes: Codable, Equatable {
        let times: [CalendarTime]

        init(_ minutes: [Int]) {
            times = minutes.map { CalendarTime(Hour: $0 / 60, Minute: $0 % 60) }
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.singleValueContainer()
            if let one = try? box.decode(CalendarTime.self) { times = [one] }
            else { times = try box.decode([CalendarTime].self) }
        }

        func encode(to encoder: Encoder) throws {
            var box = encoder.singleValueContainer()
            if times.count == 1 { try box.encode(times[0]) }
            else { try box.encode(times) }
        }
    }

    private struct Job: Codable, Equatable {
        let Label: String
        let ProgramArguments: [String]
        let StartCalendarInterval: CalendarTimes
        let RunAtLoad: Bool?
        let AssociatedBundleIdentifiers: [String]
        let LimitLoadToSessionType: String
        let ProcessType: String
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { self.errorDescription = message }
    }

    private static func launchctl(_ args: [String]) throws -> (Int32, String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }

    private func isLoaded() throws -> Bool {
        let (code, output) = try command(["print", domain + "/" + Self.label])
        if code == 113 || code == 3 { return false }
        guard code == 0 else { throw Failure("无法读取系统的后台作业状态。") }
        // Never unload a different job which happens to share the label.
        guard output.split(separator: "\n").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == "path = " + file.path
        }) else { throw Failure("系统中已存在来源不同的同名作业。") }
        return true
    }

    func reconcile(enabled: Bool, minuteOfDay: Int = defaultMinuteOfDay, prepare: Bool = false) throws {
        let fm = FileManager.default
        let helper = app.appendingPathComponent("Contents/Helpers/journal-daily-open").path
        guard (0..<1440).contains(minuteOfDay) else { throw Failure("日记后台启动时间无效。") }
        if enabled, !fm.isExecutableFile(atPath: helper) { throw Failure("安装包里缺少日记后台启动程序。") }
        let desired = Job(Label: Self.label, ProgramArguments: [helper],
                          StartCalendarInterval: CalendarTimes(JournalMorning.wakes(start: minuteOfDay, prepare: prepare)),
                          RunAtLoad: true,
                          AssociatedBundleIdentifiers: [Self.bundleID], LimitLoadToSessionType: "Aqua", ProcessType: "Background")
        var existing: Job?
        if fm.fileExists(atPath: file.path) {
            let attributes = try fm.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let previous = try? PropertyListDecoder().decode(Job.self, from: Data(contentsOf: file)),
                  previous.Label == Self.label, previous.AssociatedBundleIdentifiers == [Self.bundleID],
                  previous.ProgramArguments.count == 1,
                  previous.ProgramArguments[0].hasSuffix(".app/Contents/Helpers/journal-daily-open") else {
                throw Failure("已存在同名作业文件，无法确认归属。")
            }
            existing = previous
        }
        let loaded = try isLoaded()
        if enabled, existing == desired, loaded { return }
        if loaded {
            let (code, _) = try command(["bootout", domain + "/" + Self.label])
            if code != 0, try isLoaded() { throw Failure("系统未能停用原有的日记后台作业。") }
        }
        if !enabled {
            if existing != nil { try fm.removeItem(at: file) }
            return
        }
        if existing != desired {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .xml
            try encoder.encode(desired).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        _ = try command(["bootstrap", domain, file.path])
        // Confirm that launchd actually owns our file before showing success.
        guard try isLoaded() else {
            throw Failure("系统未能启用日记后台作业。请在「系统设置 → 通用 → 登录项与扩展」检查后台权限。")
        }
    }
}
