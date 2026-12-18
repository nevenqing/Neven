import Foundation

/// Only the local adapters know how Codex is installed. Do not inspect login
/// files, inherit an arbitrary PATH or start a process during app launch.
enum CodexCLI {
    struct Unavailable: LocalizedError {
        var errorDescription: String? { "找不到 Codex。请安装并登录 Mac 版 Codex 后重试。" }
    }

    static func executable() throws -> URL {
        #if NEVEN_STANDALONE
        throw Unavailable()
        #else
        let manager = FileManager.default
        let bundlePaths = ["/Applications", manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        let candidates = bundlePaths.map {
            $0 + "/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        } + ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = candidates.first(where: { manager.isExecutableFile(atPath: $0) }) else {
            throw Unavailable()
        }
        return URL(fileURLWithPath: path)
        #endif
    }
}

extension CodexCLI {
    enum Login: Equatable {
        case notInstalled, installed, signedIn, notConfirmed
    }

    /// The status command only checks the local login. Never surface raw
    /// CLI output (it can include account details) or submit a test prompt.
    static func checkLogin(tool: () throws -> URL = executable) async -> Login {
        guard WorkspaceConfiguration.current.allowsPersonalConnections,
              let url = try? tool() else { return .notInstalled }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = url
        process.arguments = ["login", "status"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "TMPDIR": FileManager.default.temporaryDirectory.path
        ]
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        defer { try? pipe.fileHandleForReading.close() }
        do {
            try process.run()
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while process.isRunning {
                if ContinuousClock.now >= deadline { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(80))
            }
            guard process.terminationStatus == 0,
                  let data = try pipe.fileHandleForReading.read(upToCount: 4096),
                  String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("Logged in using ChatGPT")
            else { return .notConfirmed }
            return .signedIn
        } catch {
            if process.isRunning { process.terminate() }
            return .notConfirmed
        }
    }
}
