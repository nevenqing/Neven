import SwiftUI
#if BRACKET_PUBLIC_CN && os(macOS)
import CloudKit
import Security
#endif

/// Separate signed apps. Only artificial examples go into this development zone.
@main
struct CloudTrialApp: App {
    @State private var status = "从空白资料库开始"
    @State private var running = false
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text("括号清单 · 同步验证").font(.headline)
                Text(status).multilineTextAlignment(.center)
                Text("仅使用示例数据").foregroundStyle(.secondary)
            }.padding(24).task {
                guard !running else { return }
                running = true
                await run()
                running = false
            }
        }
    }

    @MainActor private func run() async {
        let run = UUID(uuidString: trialID)!
        let noteID = UUID(uuidString: "00DFCE8A-7556-4ED1-8B9E-6F46E12EF350")!
        let root = URL.applicationSupportDirectory.appendingPathComponent(trialID).appendingPathComponent("CloudTrial")
        #if BRACKET_PUBLIC_CN
        guard PublicEdition.supportsCloud else {
            status = "当前验证程序没有公开版 iCloud 权限"
            print(status)
            return
        }
        #if os(macOS)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--audit") || args.contains("--cleanup") {
            do {
                try await inspect(run, root: root, cleanup: args.contains("--cleanup"))
                fflush(stdout)
                exit(0)
            } catch {
                print("未通过复核", type(of: error), (error as NSError).code)
                fflush(stdout)
                exit(1)
            }
        }
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("cleaned").path) {
            status = "此轮已清理，请使用新编号。"
            return
        }
        defer {
            if args.contains("--exit-at-end") { exit(status.hasPrefix("PASS ") ? 0 : 1) }
        }
        #endif
        #endif
        let prefs = UserDefaults(suiteName: "Pilot." + trialID)!
        func report(_ text: String) {
            status = text
            print(text)
            fflush(stdout)
            try? Data(text.utf8).write(to: root.appendingPathComponent("result.txt"), options: .atomic)
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
            let bytes = Data("CloudKit pilot attachment".utf8)
            let topic = CaptureCategory.task.rawValue
            let first = InboxClassificationItem(id: run.uuidString, name: "工作")
            let second = InboxClassificationItem(id: "study-" + trialID, name: "学习")
            let section = "project-" + trialID
            #if os(macOS)
            var catalog = CaptureBrowseCatalog()
            catalog.sections[topic] = [.init(id: section, name: "项目", items: [first, second])]
            catalog.diary = ["2026-06-01": [.init(id: run, time: "09:00", section: "生活", sentence: "去看展", sources: [], supplemental: false)]]
            let sync = CaptureFolderSync(store: store, preferences: prefs, localBrowseCatalog: { catalog },
                                         applyOrder: { catalog.mergeOrders($0); return true })
            if store.records.isEmpty {
                let file = root.appendingPathComponent("example.txt")
                try bytes.write(to: file)
                guard store.add("同步笔记", id: noteID, kindOverride: .thought) != nil,
                      store.add("看展", id: run, kindOverride: .task, topicID: first.id) != nil,
                      store.add("示例收藏", kindOverride: .article, attachment: .files([file])) != nil
                else { throw CaptureFolderError.localSaveFailed }
            }
            #else
            let sync = CaptureFolderSync(store: store, preferences: prefs)
            #endif
            let transport = PrivateCloud(trial: run)
            try sync.connectCloud(transport)
            var backoff: TimeInterval = 5
            for _ in 0..<36 {
                sync.syncNow()
                await sync.flushPendingChanges()
                if case .failed(let error) = sync.state {
                    report(await transport.stage + " · " + error)
                    backoff = min(60, backoff * 2)
                } else {
                    backoff = 5
                    let task = store.records.first { $0.id == run }
                    let hasNote = store.records.contains { $0.id == noteID && $0.text == "同步笔记" }
                    let ordered = { (c: CaptureBrowseCatalog?) in
                        c?.sections[topic]?.first(where: { $0.id == section })?.items.first?.id == second.id
                    }
                    #if os(macOS)
                    if ordered(catalog), let task {
                        switch task.taskMarkdown {
                        case "手机已编辑":
                            if hasNote {
                                guard store.delete(noteID) else { throw CaptureFolderError.localSaveFailed }
                                report("已收到任务修改和分类排序，验证删除")
                            }
                        case "手机已收到删除":
                            if store.wasDeleted(noteID) {
                                guard store.restoreDeleted(noteID) else { throw CaptureFolderError.localSaveFailed }
                                report("手机确认删除，验证恢复")
                            }
                        case "手机已确认恢复" where hasNote && store.records.count == 3:
                            report("PASS Mac 收到任务修改、分类排序、删除及恢复回执")
                            return
                        default: report("已提交示例，等待手机修改")
                        }
                    } else { report("等待手机调整分类") }
                    #else
                    if let task, let received = sync.browseCatalog,
                       received.diary?["2026-06-01"]?.first?.sentence == "去看展",
                       let artifact = store.records.first(where: { $0.text == "示例收藏" }),
                       case .files(let files) = artifact.attachment, let file = files.first,
                       try Data(contentsOf: file) == bytes {
                        if task.taskMarkdown == "手机已编辑", store.wasDeleted(noteID), store.records.count == 2 {
                            guard store.setTaskMarkdown("手机已收到删除", for: run) else { throw CaptureFolderError.localSaveFailed }
                            report("已收到删除，等待恢复")
                        } else if hasNote, store.records.count == 3 {
                            if task.taskMarkdown == "手机已收到删除" || task.taskMarkdown == "手机已确认恢复" {
                                guard ordered(received), task.taskMarkdown == "手机已确认恢复" ||
                                        store.setTaskMarkdown("手机已确认恢复", for: run)
                                else { throw CaptureFolderError.localSaveFailed }
                                await sync.flushPendingChanges()
                                if case .finished = sync.state {
                                    report("PASS iPhone 收到三条记录、附件、日记、删除及恢复，已回传编辑和排序")
                                    return
                                }
                            } else if task.taskMarkdown != "手机已编辑" {
                                guard ordered(received) || sync.reorderSidebar(second.id, in: .task, section: section, before: first.id),
                                      store.setTaskMarkdown("手机已编辑", for: run)
                                else { throw CaptureFolderError.localSaveFailed }
                                report("已收到笔记、任务、收藏、附件和日记，验证回传")
                            }
                        }
                    } else { report("等待 Mac 示例") }
                    #endif
                }
                try await Task.sleep(for: .seconds(backoff))
            }
            report("未完成 · " + status)
        } catch { report("未完成 " + String(describing: type(of: error)) + " " + String((error as NSError).code)) }
    }

    #if BRACKET_PUBLIC_CN && os(macOS)
    /// Read back the exact random development zone. No zone name, bundle or
    /// container may be supplied on the command line. Cleanup requires both
    /// the local Mac receipt and the phone's final acknowledgment in CloudKit.
    private func inspect(_ run: UUID, root: URL, cleanup: Bool) async throws {
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-environment" as CFString, nil) as? String == "Development",
              Bundle.main.bundleIdentifier == PublicEdition.base + ".mac",
              PublicEdition.cloudContainer == "iCloud.com.neven.bracketlist"
        else { throw CloudIdentityError.invalidContainer }
        let container = CKContainer(identifier: PublicEdition.cloudContainer)
        let owner = try await container.userRecordID()
        guard CloudOwner.matches(owner.recordName, in: root.appendingPathComponent("Replica"))
        else { throw CloudIdentityError.accountChanged }
        let database = container.privateCloudDatabase
        let zone = CKRecordZone(zoneName: "Pilot-" + run.uuidString).zoneID
        var rows = [String: CloudRow]()
        var cursor: CKServerChangeToken?
        repeat {
            let batch = try await database.recordZoneChanges(inZoneWith: zone, since: cursor, desiredKeys: ["body"])
            for (id, result) in batch.modificationResultsByID {
                let record = try result.get().record
                guard id.zoneID == zone, record.recordType == "DotPart", let data = record["body"] as? Data
                else { throw CaptureFolderError.badSnapshot }
                let row = try JSONDecoder().decode(CloudRow.self, from: data)
                try row.validate()
                guard row.name == id.recordName else { throw CaptureFolderError.badSnapshot }
                rows[row.name] = row
            }
            for deletion in batch.deletions { rows.removeValue(forKey: deletion.recordID.recordName) }
            cursor = batch.moreComing ? batch.changeToken : nil
        } while cursor != nil
        let writers = Set(rows.values.map { $0.writer })
        let items = try rows.values.filter { $0.key.hasPrefix("item.") }.flatMap {
            try JSONDecoder().decode(CaptureDocument.self, from: $0.body).records
        }
        let attachments = rows.values.compactMap { $0.asset }
        let days = rows.values.filter { $0.key.hasPrefix("day.") }
        let count = Set(items.map { $0.id }).count
        print("复核", zone.zoneName, "设备", writers.count, "记录", count, "附件", Set(attachments).count, "日记", days.count)
        let receipt = try String(contentsOf: root.appendingPathComponent("result.txt"), encoding: .utf8)
        guard receipt.hasPrefix("PASS Mac "), writers.count == 2, count == 3,
              items.contains(where: { $0.id == run && $0.taskMarkdown == "手机已确认恢复" }),
              Set(attachments) == [CloudRow.digest(Data("CloudKit pilot attachment".utf8))],
              !days.isEmpty, days.allSatisfy({ $0.key == "day.2026-06-01" })
        else { throw CloudIdentityError.incomplete }
        print("PASS 已核对云端数据和双向回执")
        guard cleanup else { return }
        guard try await container.userRecordID() == owner,
              try await database.deleteRecordZone(withID: zone) == zone
        else { throw CloudIdentityError.incomplete }
        do {
            _ = try await database.recordZone(for: zone)
            throw CloudIdentityError.incomplete
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem || error.code == .userDeletedZone {
            try Data(run.uuidString.utf8).write(to: root.appendingPathComponent("cleaned"), options: .atomic)
            print("PASS 已确认本轮测试区清除")
        }
    }
    #endif
}
