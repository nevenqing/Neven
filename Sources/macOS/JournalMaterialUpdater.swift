import CryptoKit
import Foundation

/// An optional installed publisher. A subscription grants read access only.
/// Starting the publisher requires a separate opt-in pinned to this installation.
struct JournalMaterialUpdater {
    let approval: @MainActor () -> String?
    let collect: @Sendable (Date, String) async throws -> Int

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
        })
    }

    enum Failure: LocalizedError {
        case changed, incomplete, failed, timeout
        var errorDescription: String? {
            switch self {
            case .changed: "来源或工具有变化，请重新确认本机更新。"
            case .incomplete: "微信素材尚未通过完整性检查。"
            case .failed: "微信来源工具未能更新，请检查本机连接。"
            case .timeout: "微信素材更新超时。"
            }
        }
    }

    struct Publisher: Sendable {
        let python, script, output, snapshots: URL
        let account, approval: String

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
            let config = base.appendingPathComponent(".config/wechat-diary/config.json")
            let raw = try trusted(config)
            struct Profile: Decodable { let output_root, data_dir, expected_source_id: String }
            let profile = try JSONDecoder().decode(Profile.self, from: raw)
            let output = base.appendingPathComponent(".local/share/vchat-diary")
            let snapshots = base.appendingPathComponent(".vchat/data")
            guard !profile.expected_source_id.isEmpty, profile.output_root == output.path, profile.data_dir == snapshots.path,
                  output.resolvingSymlinksInPath().path == output.path, snapshots.resolvingSymlinksInPath().path == snapshots.path,
                  let entry = [".local/share/wechat-diary", ".codex/skills/wechat-diary"]
                    .map({ base.appendingPathComponent($0 + "/scripts/collect.py") })
                    .first(where: { fm.fileExists(atPath: $0.path) }),
                  let python = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]
                    .first(where: fm.isExecutableFile(atPath:)) else { throw Failure.changed }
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
            let process = Process()
            process.executableURL = python
            process.arguments = ["-B", "-E", "-s", script.path, "collect", "--date", key, "--timezone", "Asia/Shanghai"]
            process.currentDirectoryURL = script.deletingLastPathComponent()
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            process.environment = ["HOME": home, "TZ": "Asia/Shanghai", "LANG": "en_US.UTF-8",
                "PATH": home + "/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            let started = Date()
            let deadline = ProcessInfo.processInfo.systemUptime + 480
            try process.run()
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
            guard process.terminationReason == .exit && process.terminationStatus == 0 else { throw Failure.failed }
            let new = try batches(directory).subtracting(before)
            guard new.count == 1, let batch = new.first else { throw Failure.incomplete }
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
                  stamp >= started.addingTimeInterval(-2), stamp <= Date.now.addingTimeInterval(5) else { throw Failure.incomplete }
            // Reuse the same bounded parser, account and message count checks as a subscribed folder.
            let checked = try WeChatJournalDailyExport.readSubscription(day: day, root: output, fingerprint: account)
            guard !checked.needsSourceRefresh else { throw Failure.incomplete }
            return row.unique_messages
        }
    }
}
