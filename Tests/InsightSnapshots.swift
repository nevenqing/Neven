import SwiftUI

@main @MainActor
enum InsightSnapshots {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                let store = CaptureStore(fileURL: url.appendingPathComponent(UUID().uuidString + ".json"))
                var catalog = CaptureBrowseCatalog().unifiedNotes
                catalog.sections["idea", default: []].append(.init(id: "sample", name: "主题", items: [.init(id: "ui", name: "产品与设计")]))
                let sync = CaptureFolderSync(store: store, preferences: UserDefaults(suiteName: UUID().uuidString)!, localBrowseCatalog: { catalog })
                for title in ["产品设计 · 整理列表图标", "明天联系设计师", "明天联系设计师", "周末的花市", "产品设计 · 缩小标题字号"] {
                    _ = store.add(title, kindOverride: .thought, quickMemoText: title)
                }
                for (name, dark, filter) in [("filing", false, InboxSmartFilter.ideaUnsorted), ("connections", true, .ideaAll)] {
                    let request = ContextInsightRequest(title: filter.title, category: .idea, filter: filter, records: store.records)
                    let view = ContextInsightView(request: request, sync: sync, store: store, onOpenChat: {})
                    let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
                    let frame = NSRect(x: -15000, y: -15000, width: 500, height: 550)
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
                precondition(store.records.count == 5 && store.filingReceipts.isEmpty && store.records.allSatisfy { $0.topicAssignment == nil })
                print("PASS read-only Mac preview")
                exit(0)
            } catch { print(error); exit(1) }
        }
        app.run()
    }
}
