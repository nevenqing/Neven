import CryptoKit
import Foundation

enum NowDotClient: String, CaseIterable, Codable, Identifiable {
    case codex = "Codex"
    case buddy = "WorkBuddy"
    case jarvis = "Jarvis"
    var id: Self { self }
}

struct NowDotAccess: Codable, Equatable {
    var secret = NowDotWire.digest(UUID().uuidString + UUID().uuidString)
    var modules: Set<String> = []
    var create = true
    var edit = false
    var results = true
    var attachments = false
    static func key(_ client: NowDotClient) -> String { "nowdot.mcp.access.v1." + client.rawValue }
    static func load(_ client: NowDotClient, defaults: UserDefaults = .standard) -> Self? {
        guard WorkspaceConfiguration.current.allowsPersonalConnections,
            let data = defaults.data(forKey: key(client))
        else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save(_ client: NowDotClient, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(client))
    }

    // A handoff authorizes one append only. No reusable credential appears in the agent's task.
    func receipt(id: UUID, nonce: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data((id.uuidString + "|" + nonce).utf8), using: key)
        return nonce + "." + Data(mac).base64EncodedString()
    }
    func accepts(_ ticket: String, id: UUID, now: Date = Date()) -> Bool {
        let parts = ticket.split(separator: ".")
        guard parts.count == 3, let time = TimeInterval(parts[0]), UUID(uuidString: String(parts[1])) != nil,
            (0...7 * 86400).contains(now.timeIntervalSince1970 - time)
        else { return false }
        return receipt(id: id, nonce: parts.prefix(2).joined(separator: ".")) == ticket
    }
    static func handoff(_ prompt: String, task: UUID, client: NowDotClient, defaults: UserDefaults = .standard) -> String {
        guard let access = load(client, defaults: defaults), access.results else { return prompt }
        let nonce = String(Int(Date().timeIntervalSince1970)) + "." + UUID().uuidString
        let ticket = access.receipt(id: task, nonce: nonce)
        return prompt + """


            执行结束后，请用 nowdot 的 report_result 将实际结果、验证和遗留问题简要回传原任务，不要勾选完成。仅使用该工具，若不可用请在对话中说明，不要直接操作本机数据库。
            id=\(task.uuidString)
            request_id=\(nonce)
            receipt=\(ticket)
            """
    }
}

struct NowDotRegistration {
    struct Problem: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }
    let home: URL
    let helper: URL
    let codexHome: URL
    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/nowdot-mcp"),
        codexHome: URL? = nil
    ) {
        self.home = home
        self.helper = helper
        self.codexHome = codexHome ?? home.appendingPathComponent(".codex")
    }

    func file(_ client: NowDotClient) -> URL {
        if client == .jarvis {
            return home.appendingPathComponent("Library/Application Support/JarvisVoiceLab/Connections/nowdot.json")
        }
        return client == .codex ? codexHome.appendingPathComponent("config.toml") : home.appendingPathComponent(".workbuddy/mcp.json")
    }
    private func entry(_ secret: String) -> [String: Any] {
        [
            "type": "stdio", "command": helper.path, "args": [String](), "env": [NowDotWire.environmentKey: secret],
            "defer_loading": false,
        ]
    }
    func buddyJSON(_ secret: String) -> String {
        String(decoding: NowDotWire.encode(["mcpServers": [NowDotWire.server: entry(secret)]]), as: UTF8.self)
    }

    private func codexBlock(_ secret: String) throws -> String {
        let path = try JSONEncoder().encode(helper.path)
        let quoted = String(decoding: path, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        return """

            # NowDot MCP (managed)
            [mcp_servers.nowdot]
            command = \(quoted)
            args = []
            env = { \(NowDotWire.environmentKey) = "\(secret)" }
            # End NowDot MCP

            """
    }

    func matches(_ client: NowDotClient, secret: String) -> Bool {
        guard let input = try? Data(contentsOf: file(client)) else { return false }
        if client == .codex {
            guard let block = try? codexBlock(secret) else { return false }
            return String(decoding: input, as: UTF8.self).contains(block)
        }
        let servers = NowDotWire.object(input)?["mcpServers"] as? [String: Any]
        guard let saved = servers?[NowDotWire.server] as? [String: Any] else { return false }
        return saved["command"] as? String == helper.path
            && (saved["env"] as? [String: String])?[NowDotWire.environmentKey] == secret
    }

    /// Change just our own named entry. Never replace a custom server or a concurrently edited config.
    func change(_ client: NowDotClient, secret: String, connect: Bool) throws {
        let fm = FileManager.default
        let file = file(client)
        if client == .jarvis {
            for directory in [file.deletingLastPathComponent(), file.deletingLastPathComponent().deletingLastPathComponent()] {
                if (try? fm.destinationOfSymbolicLink(atPath: directory.path)) != nil {
                    throw Problem("连接目录为链接，请检查后重试。")
                }
            }
        }
        if connect && !fm.isExecutableFile(atPath: helper.path) { throw Problem("未找到连接组件，请检查安装。") }
        let conflict = Problem("已有同名配置或格式不兼容，已保留原文件。请检查 " + file.lastPathComponent + "。")
        if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw conflict }
        let exists = fm.fileExists(atPath: file.path)
        guard exists || connect else { return }
        let original = exists ? try Data(contentsOf: file) : Data()
        let output: Data
        if client == .codex {
            guard var text = String(data: original, encoding: .utf8) else { throw conflict }
            let block = try codexBlock(secret)
            if connect {
                if text.contains(block) { return }
                guard
                    text.range(
                        of:
                            #"(?im)^\s*\[\s*["']?mcp_servers["']?\s*\.\s*["']?nowdot["']?\s*[.\]]|^\s*mcp_servers\s*=|^\s*["']?nowdot["']?\s*="#,
                        options: .regularExpression) == nil
                else { throw conflict }
                text += block
            } else {
                guard let range = text.range(of: block) else { throw conflict }
                text.removeSubrange(range)
            }
            output = Data(text.utf8)
        } else {
            guard var root = original.isEmpty ? [:] : NowDotWire.object(original),
                var servers = (root["mcpServers"] ?? [String: Any]()) as? [String: Any]
            else { throw conflict }
            if let current = servers[NowDotWire.server] {
                guard let item = current as? [String: Any],
                    (item["env"] as? [String: String])?[NowDotWire.environmentKey] == secret,
                    item["command"] as? String == helper.path
                else { throw conflict }
                if connect { return }
                servers.removeValue(forKey: NowDotWire.server)
            } else if connect {
                servers[NowDotWire.server] = entry(secret)
            } else {
                return
            }
            root["mcpServers"] = servers
            output = try JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        let directory = file.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = directory.appendingPathComponent(".nowdot-" + UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        guard fm.createFile(atPath: stage.path, contents: output, attributes: [.posixPermissions: 0o600]),
            try Data(contentsOf: stage) == output,
            exists ? (try Data(contentsOf: file) == original) : !fm.fileExists(atPath: file.path)
        else { throw conflict }
        guard rename(stage.path, file.path) == 0 else { throw Problem("保存失败，请检查配置文件的写入权限。") }
    }
}
