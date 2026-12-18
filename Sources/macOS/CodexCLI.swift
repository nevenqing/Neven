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
