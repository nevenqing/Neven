import AppKit
import CryptoKit
import Foundation

/// An optional installed publisher. A subscription grants read access only.
/// Starting the publisher requires a separate opt-in pinned to this installation.
struct JournalMaterialUpdater {
    @TaskLocal static var scheduledPublisher: String?
    let approval: @MainActor () -> String?
    let collect: @Sendable (Date, String) async throws -> Int

    var hasVerifiedExport: @Sendable (Date, String) async -> Bool = { _, _ in false }

    @MainActor static func installed(_ defaults: UserDefaults) -> Self? {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled, defaults === UserDefaults.standard else { return nil }
        return Self(approval: {
            guard let tool = try? Publisher.discover(), !WeChatSubscription.disconnected(in: defaults) else { return nil }
            if WeChatSubscription.hasBinding(in: defaults) {
                guard let binding = try? WeChatSubscription.load(from: defaults),
                      binding.matchesPublisher(account: tool.account, daily: tool.output, snapshots: tool.snapshots) else { return nil }
            } else {
                // Previously configured personal profiles only. A clean profile
                // always needs an explicit source confirmation first.
                guard WorkspaceConfiguration.current.allowsLegacyDefaults(defaults),
                      !defaults.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey),
                      !WeChatJournalSource.hasExportFolder, !WeChatJournalDatabaseSettings.hasSelectedSource else { return nil }
            }
            return tool.approval
        }, collect: { day, approval in
            let task = Task.detached(priority: .utility) {
                let tool = try Publisher.discover()
                guard tool.approval == approval else { throw Failure.changed }
                return try await tool.run(day)
            }
            return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        }, hasVerifiedExport: { date, pin in
            await Task.detached(priority: .utility) {
                guard let tool = try? Publisher.discover(), tool.approval == pin else { return false }
                return tool.hasFreshBatch(date)
            }.value
        })
    }

    enum Failure: String, LocalizedError, Codable {
        case changed, incomplete, failed, timeout, folder, connection, dependency
        // Only a short set of known producer categories may reach the UI or preferences.
        static func classify(_ data: Data) -> Self {
            let text = String(decoding: data, as: UTF8.self)
            if text.contains("WECHAT_SOURCE_NOT_FOUND") { return .folder }
            if text.contains("ACCOUNT_SOURCE_MISMATCH") || text.contains("已确认账号不一致") { return .changed }
            if text.contains("CACHED_KEYS_") || text.contains("NO_VALID_CACHED_KEYS") { return .connection }
            if text.contains("VCHAT_PRODUCER_UNAVAILABLE") { return .dependency }
            return .failed
        }

        var errorDescription: String? {
            switch self {
            case .changed: "来源或工具有变化，请重新确认本机更新。"
            case .incomplete: "微信素材尚未通过完整性检查。"
            case .failed: "微信来源工具未能更新，请检查本机连接。"
            case .timeout: "微信素材更新超时。"
            case .folder: "无法访问本机微信文件夹，请确认已登录并允许读取。"
            case .connection: "微信来源工具需要重新连接，请在工具内确认账号。"
            case .dependency: "本机微信来源工具不可用，请检查安装。"
            }
        }
    }

    // Request only the source directory selected in the system picker.
    // Do not infer permission from an existing export or ask for full disk access.
    private static let folderKey = "journal.wechat.publisher.folder.v1"
    private static var sourceFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", isDirectory: true)
    }

    @MainActor static func requestFolderAccess() throws -> Bool {
        let tool = try Publisher.discover()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = sourceFolder
        panel.message = "选择微信文件夹 xwechat_files，用于在这台 Mac 更新已连接账号的日记素材。"
        panel.prompt = "允许读取"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard url.standardizedFileURL.path == sourceFolder.standardizedFileURL.path,
              try Publisher.discover().approval == tool.approval else { throw Failure.folder }
        let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set([tool.approval: bookmark], forKey: folderKey)
        return true
    }

    static func forgetFolder(_ defaults: UserDefaults) { defaults.removeObject(forKey: folderKey) }

    private static func grantedFolder(_ approval: String) -> URL? {
        var stale = false
        guard let data = UserDefaults.standard.dictionary(forKey: folderKey)?[approval] as? Data,
              let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              !stale, url.standardizedFileURL.path == sourceFolder.standardizedFileURL.path else { return nil }
        return url
    }

    struct Publisher: Sendable {
        let python, script, output, snapshots: URL
        let account, approval: String

        /// Diagnostics are read-only. Finding the tool neither grants access nor
        /// proves it can update a particular account in the background.
        enum SetupIssue: Error {
            case missingTool, missingAccount, missingRuntime, incomplete

            var hint: String {
                switch self {
                case .missingTool: "未找到微信日记更新工具。可改用已授权工具每天发布的 vchat 快照或按日导出。"
                case .missingAccount: "已找到更新工具。请先在工具中连接自己的微信账号，完成首次同步后重新检查。"
                case .missingRuntime: "更新工具缺少 Python 3 运行环境。请先修复工具安装，或使用每天更新的导出文件夹。"
                case .incomplete: "更新工具或账号配置未通过检查。请在工具中重新确认账号，检查安装和文件权限。"
                }
            }
        }

        private static let configPath = ".config/wechat-diary/config.json"
        private static let runtimePaths = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]

        private static func entry(in base: URL) -> URL? {
            [".local/share/wechat-diary", ".codex/skills/wechat-diary"]
                .map { base.appendingPathComponent($0 + "/scripts/collect.py") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }

        static func inspectInstallation(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Result<Self, SetupIssue> {
            let base = home.resolvingSymlinksInPath()
            let fm = FileManager.default
            guard entry(in: base) != nil else { return .failure(.missingTool) }
            guard fm.fileExists(atPath: base.appendingPathComponent(configPath).path) else { return .failure(.missingAccount) }
            guard runtimePaths.contains(where: fm.isExecutableFile(atPath:)) else { return .failure(.missingRuntime) }
            do { return .success(try discover(home: base)) }
            catch { return .failure(.incomplete) }
        }

        static func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        private static func trusted(_ url: URL) throws -> Data {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            guard a[.type] as? FileAttributeType == .typeRegular,
                  a[.ownerAccountID] as? UInt32 == getuid(),
                  let mode = a[.posixPermissions] as? Int, mode & 0o022 == 0,
                  let size = a[.size] as? Int, size > 0, size < 1_048_576,
                  url.resolvingSymlinksInPath().path == url.path else { throw Failure.changed }
            return try Data(contentsOf: url)
        }

        static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Self {
            let fm = FileManager.default
            let base = home.resolvingSymlinksInPath()
            let config = base.appendingPathComponent(configPath)
            let raw = try trusted(config)
            struct Profile: Decodable { let output_root, data_dir, expected_source_id: String }
            let profile = try JSONDecoder().decode(Profile.self, from: raw)
            let output = base.appendingPathComponent(".local/share/vchat-diary")
            let snapshots = base.appendingPathComponent(".vchat/data")
            guard !profile.expected_source_id.isEmpty, profile.output_root == output.path, profile.data_dir == snapshots.path,
                  output.resolvingSymlinksInPath().path == output.path, snapshots.resolvingSymlinksInPath().path == snapshots.path,
                  let entry = entry(in: base),
                  let python = runtimePaths.first(where: fm.isExecutableFile(atPath:)) else { throw Failure.changed }
            let helper = entry.deletingLastPathComponent().appendingPathComponent("refresh_cached.py")
            let executable = URL(fileURLWithPath: python).resolvingSymlinksInPath()
            let files = try [raw, trusted(entry), trusted(helper)].map(digest)
            let pin = digest(Data((files + [entry.path, executable.path]).joined(separator: "\n").utf8))
            return Self(python: executable, script: entry, output: output, snapshots: snapshots,
                        account: digest(Data(profile.expected_source_id.utf8)), approval: pin)
        }

        private func batches(_ directory: URL) throws -> Set<URL> {
            guard directory.resolvingSymlinksInPath().path == directory.path else { throw Failure.changed }
            if !FileManager.default.fileExists(atPath: directory.path) { return [] }
            // Rebuild child paths from the verified root. URL enumeration on
            // macOS can spell the same temp folder as /private/var or /var.
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            return Set(names.filter { $0.hasPrefix("run-") }
                .map { directory.appendingPathComponent($0, isDirectory: true) }
                .filter { $0.resolvingSymlinksInPath().path == $0.path })
        }

        func run(_ day: Date) async throws -> Int {
            let key = DiaryBrowser.key(day)
            let directory = output.appendingPathComponent(key)
            let before = try batches(directory)
            let access = JournalMaterialUpdater.grantedFolder(approval)
            let scoped = access?.startAccessingSecurityScopedResource() == true
            defer { if scoped { access?.stopAccessingSecurityScopedResource() } }
            let process = Process()
            process.executableURL = python
            process.arguments = ["-B", "-E", "-s", script.path, "collect", "--date", key, "--timezone", "Asia/Shanghai"]
            process.currentDirectoryURL = script.deletingLastPathComponent()
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            process.environment = ["HOME": home, "TZ": "Asia/Shanghai", "LANG": "en_US.UTF-8",
                "PATH": home + "/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            try Task.checkCancellation()
            let started = Date()
            let deadline = ProcessInfo.processInfo.systemUptime + 480
            try process.run()
            let category = Task.detached(priority: .utility) {
                let reader = errors.fileHandleForReading
                defer { try? reader.close() }
                var prefix = Data()
                while let part = try? reader.read(upToCount: 4096), !part.isEmpty {
                    if prefix.count < 4096 { prefix.append(part.prefix(4096 - prefix.count)) }
                }
                return Failure.classify(prefix)
            }
            while process.isRunning {
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime > deadline {
                    process.terminate()
                    try Task.checkCancellation()
                    throw Failure.timeout
                }
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { if process.isRunning { process.terminate() }; throw error }
            }
            try Task.checkCancellation()
            guard process.terminationReason == .exit && process.terminationStatus == 0 else {
                throw await category.value
            }
            let new = try batches(directory).subtracting(before)
            guard new.count == 1, let batch = new.first else { throw Failure.incomplete }
            return try validate(batch, day: day, after: started.addingTimeInterval(-2)).count
        }

        // A separate authorized publisher may already have covered yesterday.
        // Verify the same identity and post-midnight receipt. Never report this
        // as a successful launch of our own publisher.
        func hasFreshBatch(_ day: Date) -> Bool {
            verifiedDay(day) != nil
        }

        func verifiedDay(_ day: Date) -> WeChatJournalSourceDay? {
            guard let end = DiaryBrowser.calendar.dateInterval(of: .day, for: day)?.end,
                  end <= .now, let candidates = try? batches(output.appendingPathComponent(DiaryBrowser.key(day))) else { return nil }
            for batch in candidates.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                if let result = try? validate(batch, day: day, after: end) { return result.day }
            }
            return nil
        }

        private func validate(_ batch: URL, day: Date, after earliest: Date) throws -> (count: Int, day: WeChatJournalSourceDay) {
            let key = DiaryBrowser.key(day)
            let receipt = try Self.trusted(batch.appendingPathComponent("manifest.json"))
            struct Receipt: Decodable {
                struct Source: Decodable { let id: String; let verified: Bool }
                struct Coverage: Decodable { let all_snapshot_message_shards_counted: Bool }
                let source_identity: Source
                let coverage: Coverage
                let date, timezone, snapshot_created_at: String
                let export_complete, reused_snapshot: Bool
                let schema_version, pages, unique_messages: Int
            }
            let row = try JSONDecoder().decode(Receipt.self, from: receipt)
            let iso = ISO8601DateFormatter()
            iso.formatOptions.insert(.withFractionalSeconds)
            guard row.date == key, row.timezone == "Asia/Shanghai", row.export_complete, !row.reused_snapshot,
                  row.schema_version == 1, row.pages > 0, row.unique_messages >= 0,
                  row.source_identity.verified, Self.digest(Data(row.source_identity.id.utf8)) == account,
                  row.coverage.all_snapshot_message_shards_counted,
                  let stamp = iso.date(from: row.snapshot_created_at) ?? ISO8601DateFormatter().date(from: row.snapshot_created_at),
                  stamp >= earliest, stamp <= Date.now.addingTimeInterval(5) else { throw Failure.incomplete }
            // Reuse the same bounded parser, account and message count checks as a subscribed folder.
            let checked = try WeChatJournalDailyExport.readSubscription(day: day, root: output, fingerprint: account, requiredBatch: batch)
            guard !checked.needsSourceRefresh, try Self.trusted(batch.appendingPathComponent("manifest.json")) == receipt else {
                throw Failure.incomplete
            }
            return (row.unique_messages, checked)
        }
    }
}
