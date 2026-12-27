import SwiftUI

@main @MainActor
enum InsightSnapshots {
    private static let topics: [(name: String, notes: [String])] = [
        ("产品设计", [
            "精简第一次打开应用时的引导",
            "笔记和任务的编辑手感",
            "给移动端增加可直接拖动调整分类的画板，并保持拖动时的布局稳定",
            "留白与字号的对比",
            "桌面端快捷录入"
        ]),
        ("阅读计划", ["下个月的书单", "重读《小王子》", "周末读书会摘录"]),
        ("户外旅行", ["徒步路线和海拔", "春天去大理"]),
        ("家庭生活", ["周末全家做披萨", "阳台上的薄荷"])
    ]

    static func main() {
        precondition(UserDefaults.standard.string(forKey: CaptureModelPreferences.providerKey) == "disabled")
        precondition(CaptureModelPreferences.config == nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                let store = CaptureStore(fileURL: url.appendingPathComponent(UUID().uuidString + ".json"))
                var seed = CaptureBrowseCatalog()
                let items = topics.enumerated().map { InboxClassificationItem(id: "sample-\($0.offset)", name: $0.element.name) }
                seed.sections[CaptureCategory.idea.rawValue] = [.init(id: "sample", name: "主题", items: items)]
                let catalog = seed.unifiedNotes
                for (name, notes) in topics {
                    for title in notes {
                        let text = "\(title)\n\(name) · \(name.prefix(2)) \(name.suffix(2))"
                        _ = store.add(text, kindOverride: .thought, quickMemoText: text)
                    }
                }
                let unmatched = "试音，能听到吗？"
                _ = store.add(unmatched, kindOverride: .thought, quickMemoText: unmatched)
                let before = store.records
                precondition("👨🏻‍💻 工作".topicEmoji == "👨🏻‍💻" && "1月".topicEmoji == nil)
                let groups = CategoryBoardGroup.groups(category: .idea, records: before,
                    topics: items + [items[0]], topicID: { $0.id == before[0].id ? "removed" : items[1].id }, order: [:])
                precondition(groups.count == items.count + 1)
                precondition(groups[0].id == items[1].id && groups[0].records == Array(before.dropFirst()))
                precondition(groups[1].topic == nil && groups[1].records == [before[0]])
                let pinned = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1.id, $0) })
                let updated = CategoryBoardGroup.groups(category: .idea, records: before, topics: items,
                    topicID: { _ in items[0].id }, order: pinned)
                precondition(updated.map(\.id) == groups.map(\.id) && updated[0].records.isEmpty)
                let request = ContextInsightRequest(title: InboxSmartFilter.ideaUnsorted.title, category: .idea,
                                                    filter: .ideaUnsorted, records: before)
                let result = InsightAnalysis.build(request, catalog: catalog, examples: before)
                precondition(result.output.choices.count == before.count)
                precondition(result.output.choices.filter { $0.topic < 0 }.count == 1)
                for (id, topic) in topics.enumerated() {
                    let titles = result.output.choices.filter { $0.topic == id }.map { result.input.entries[$0.entry].title }
                    precondition(Set(titles) == Set(topic.notes), "Expected suggestions for \(topic.name)")
                }
                let suite = "org.bracket.tests.filing." + UUID().uuidString
                let defaults = UserDefaults(suiteName: suite)!
                let sync = CaptureFolderSync(store: store, preferences: defaults, localBrowseCatalog: { catalog })
                for dark in [false, true] {
                    let name = dark ? "filing-dark" : "filing-light"
                    let view = ContextInsightView(request: request, sync: sync, store: store)
                    let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
                    let frame = NSRect(x: -15000, y: -15000, width: 780, height: 570)
                    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = host
                    window.setFrame(frame, display: true)
                    window.orderBack(nil)
                    try await Task.sleep(for: .milliseconds(1100))
                    host.layoutSubtreeIfNeeded()
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: url.appendingPathComponent(name + ".png"))
                    window.close()
                }
                defaults.removePersistentDomain(forName: suite)
                precondition(store.records == before && store.filingReceipts.isEmpty)
                print("PASS read-only Mac filing board, 4 topics, 12 suggestions + 1 unfiled, light and dark")
                exit(0)
            } catch { print(error); exit(1) }
        }
        app.run()
    }
}
