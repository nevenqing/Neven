import SwiftUI

/// Separate signed apps. Only artificial examples go into this development zone.
@main
struct CloudTrialApp: App {
    @State private var status = "从空白资料库开始"
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text("括号清单 · 同步验证").font(.headline)
                Text(status).multilineTextAlignment(.center)
                Text("仅使用示例数据").foregroundStyle(.secondary)
            }.padding(24).task { await run() }
        }
    }

    @MainActor private func run() async {
        let run = UUID(uuidString: trialID)!
        let noteID = UUID(uuidString: "00DFCE8A-7556-4ED1-8B9E-6F46E12EF350")!
        let root = URL.applicationSupportDirectory.appendingPathComponent(trialID).appendingPathComponent("CloudTrial")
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
            for _ in 0..<16 {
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
        } catch { report("未完成 " + String(describing: type(of: error)) + " " + String((error as NSError).code)) }
    }
}
