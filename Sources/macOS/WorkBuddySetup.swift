import Foundation
import CryptoKit
import Security

/// Pin an upstream release instead of executing an installer script or changing PATH.
enum BuddyInstaller {
    enum Issue: LocalizedError {
        case download, integrity, unpack, signature, unavailable, login, expired
        var errorDescription: String? {
            switch self {
            case .download: "无法下载腾讯连接工具。请检查网络后重试。"
            case .integrity: "下载的文件与已核验版本不一致，已停止安装。"
            case .unpack: "无法准备连接工具，请检查可用空间后重试。"
            case .signature: "未通过腾讯签名验证，已停止安装。"
            case .unavailable: "连接工具暂时不可用。请重新检测，或使用「复制并打开」。"
            case .login: "无法启动腾讯授权。请重新连接，或使用「复制并打开」。"
            case .expired: "本次授权已超时，请重新连接。"
            }
        }
    }
    #if arch(arm64)
    static let arch = "arm64"
    static let hash = "0e1167868c64173d06842ec3d689dae3b22d91fe77e12c7cdb773b75e9f55655"
    #else
    static let arch = "x86_64"
    static let hash = "b916603845c91c5f00b2901b54745244283ae5ea488eaa66f38057fc420d9cc1"
    #endif

    static func verify(_ file: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags()
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "FN2V63AD2J" and identifier "codebuddy""#
        guard SecStaticCodeCreateWithPath(file as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw Issue.signature }
    }

    static func install(home: URL = FileManager.default.homeDirectoryForCurrentUser) async throws -> AIInstallations.Command {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { throw Issue.unavailable }
        let target = AIInstallations.buddyFolder(home: home)
        let tool = target.appendingPathComponent("codebuddy")
        let files = FileManager.default
        if files.fileExists(atPath: tool.path) {
            try verify(tool)
            return .init(tool: tool)
        }
        let parent = target.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        let archive = stage.appendingPathComponent("package.tgz")
        let package = stage.appendingPathComponent("package")
        try files.createDirectory(at: package, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let server = "https://acc-1258344699.cos.accelerate.myqcloud.com/@tencent-ai/codebuddy-code/releases/download/"
        let url = URL(string: server + target.lastPathComponent + "/codebuddy-code_Darwin_\(arch).tar.gz")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 480
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (file, response) = try await session.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else { throw Issue.download }
            try files.moveItem(at: file, to: archive)
        } catch {
            try Task.checkCancellation()
            throw Issue.download
        }
        try Task.checkCancellation()
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == hash else { throw Issue.integrity }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", package.path, "codebuddy", "vendor"]
        tar.standardInput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        defer { if tar.isRunning { tar.terminate() } }
        while tar.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        guard tar.terminationStatus == 0 else { throw Issue.unpack }
        try verify(package.appendingPathComponent("codebuddy"))
        try Task.checkCancellation()
        try files.moveItem(at: package, to: target)
        return .init(tool: tool)
    }
}

/// The official client owns browser authorization and saves the resulting login.
/// Inspect only the interactive stage, never parse a callback, URL or credential.
enum BuddyAuthorization {
    enum Site { case china, international }
    enum Event { case chooseSite, browser }

    static func start(command: AIInstallations.Command, site: Site,
                      home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      event: (Event) async throws -> Void) async throws {
        guard WorkspaceConfiguration.current.allowsPersonalConnections,
              command.arguments.isEmpty else { throw BuddyInstaller.Issue.unavailable }
        if command.tool == AIInstallations.buddyFolder(home: home).appendingPathComponent("codebuddy") {
            try BuddyInstaller.verify(command.tool)
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("neven-login-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 132, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw BuddyInstaller.Issue.login }
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? reader.close(); try? terminal.close() }
        guard fcntl(master, F_SETFL, O_NONBLOCK) == 0 else { throw BuddyInstaller.Issue.login }
        let process = Process()
        process.currentDirectoryURL = directory
        process.executableURL = command.tool
        // A positional /login can be sent as a model prompt by CodeBuddy.
        // Start empty, then use the interactive command menu if needed.
        process.arguments = ["--strict-mcp-config", "--tools", "", "--setting-sources", "user",
                             "--settings", #"{"disableAllHooks":true}"#]
        process.environment = ["HOME": home.path, "TMPDIR": fm.temporaryDirectory.path,
                               "PATH": command.tool.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                               "TERM": "xterm-256color"]
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = terminal
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
        }
        var bytes = [UInt8](repeating: 0, count: 16384)
        var buffer = Data()
        enum Launch { case opening, typing, choosing, authorizing }
        var stage = Launch.opening
        var folderConfirmed = false
        var highlighted = false
        var browser = false
        var deadline = ContinuousClock.now.advanced(by: .seconds(35))
        while process.isRunning {
            try Task.checkCancellation()
            if ContinuousClock.now > deadline {
                throw browser ? BuddyInstaller.Issue.expired : BuddyInstaller.Issue.login
            }
            let count = read(master, &bytes, bytes.count)
            guard count > 0 else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            // Keep partial UTF-8 characters (notably the selection arrow) across reads.
            buffer.append(contentsOf: bytes.prefix(count))
            if buffer.count > 32000 { buffer.removeFirst(buffer.count - 16000) }
            let screen = String(decoding: buffer, as: UTF8.self)
                .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            if !folderConfirmed, stage == .opening, screen.contains("Do you trust the files in this folder?"),
               screen.contains("1. Trust folder only"), screen.contains("4. No, exit") {
                // Only the freshly created empty directory, never its parent or the user's workspace.
                guard try fm.contentsOfDirectory(atPath: directory.path).isEmpty else { throw BuddyInstaller.Issue.login }
                try reader.write(contentsOf: Data("\r".utf8))
                buffer.removeAll()
                folderConfirmed = true
            } else if stage != .authorizing, screen.contains("Select login method:") {
                stage = .choosing
                guard screen.contains("Enter to login") else { continue }
                let wanted = site == .china ? "Chinese" : "International"
                if screen.contains("❯ Log in via \(wanted) Site") {
                    try await event(.chooseSite)
                    try Task.checkCancellation()
                    try reader.write(contentsOf: Data("\r".utf8))
                    stage = .authorizing
                    buffer.removeAll()
                } else if !highlighted && screen.contains("❯ Log in via \(site == .china ? "International" : "Chinese") Site") {
                    try reader.write(contentsOf: Data((site == .china ? "\u{1b}[A" : "\u{1b}[B").utf8))
                    highlighted = true
                    buffer.removeAll()
                }
            } else if stage == .opening, screen.contains("CodeBuddy Code"), screen.contains("? for shortcuts") {
                try reader.write(contentsOf: Data("/login".utf8))
                stage = .typing
                buffer.removeAll()
            } else if stage == .typing, screen.contains("/login"), screen.contains("Switch Tencent Cloud CodeBuddy accounts") {
                try reader.write(contentsOf: Data("\r".utf8))
                stage = .choosing
                buffer.removeAll()
            } else if stage == .authorizing {
                if screen.localizedCaseInsensitiveContains("failed to login") { throw BuddyInstaller.Issue.login }
                if !browser && (screen.contains("Waiting for auth") || screen.contains("Browser didn't open")) {
                    deadline = .now.advanced(by: .seconds(240))
                    browser = true
                    try await event(.browser)
                    buffer.removeAll()
                }
                if browser && ["login successful", "logged in as", "successfully logged in", "登录成功"].contains(where: screen.localizedCaseInsensitiveContains) {
                    return
                }
            }
        }
        if !browser || process.terminationStatus != 0 { throw BuddyInstaller.Issue.login }
    }
}
