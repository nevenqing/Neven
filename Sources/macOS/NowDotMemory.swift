import Foundation
import SwiftUI

/// Explicit, user-authored facts. Neither part of Capture nor indexed as regular notes.
/// The file is local to the workspace. A client sees only enabled rows via the bridge.
@MainActor
final class NowDotMemory: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        enum Kind: String, CaseIterable, Codable {
            case profile = "个人背景", preference = "交流偏好", work = "工作方式", goal = "长期目标", other = "其他"
        }
        var id = UUID()
        var kind: Kind = .preference
        var text = ""
        var enabled = true
        var updated = Date()
    }

    private struct Document: Codable {
        let version: Int
        let items: [Entry]
    }
    private typealias Problem = NowDotRegistration.Problem
    @Published private(set) var items: [Entry] = []
    @Published private(set) var unavailable = false
    private let url: URL
    private var original: Data?
    static let maximum = 300

    init(directory: URL) {
        url = directory.appendingPathComponent("PersonalMemory/entries.json")
        reload()
    }

    private func bytes() throws -> Data? {
        let manager = FileManager.default
        for path in [url.deletingLastPathComponent(), url] {
            if (try? manager.destinationOfSymbolicLink(atPath: path.path)) != nil {
                throw Problem("个人记忆路径有变化，请检查文件。")
            }
        }
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func reload() {
        do {
            let data = try bytes()
            var rows: [Entry] = []
            if let data {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let doc = try decoder.decode(Document.self, from: data)
                guard doc.version == 1, Set(doc.items.map(\.id)).count == doc.items.count,
                      doc.items.allSatisfy({ Self.valid($0.text) }) else { throw Problem("格式不兼容") }
                rows = doc.items
            }
            original = data
            items = rows
            unavailable = false
        } catch {
            original = nil
            items = []
            unavailable = true
        }
    }

    private func commit(_ entries: [Entry]) throws {
        guard !unavailable, try bytes() == original else {
            throw Problem("文件已更改或无法读取，请重新载入后再试。")
        }
        let manager = FileManager.default
        let folder = url.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Document(version: 1, items: entries))
        let stage = folder.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: stage) }
        guard manager.createFile(atPath: stage.path, contents: data, attributes: [.posixPermissions: 0o600]),
              try Data(contentsOf: stage) == data, try bytes() == original,
              rename(stage.path, url.path) == 0 else { throw Problem("未能保存，原文件保持不变。") }
        original = data
        items = entries
    }

    private static func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= maximum && text.utf8.count <= 1800
    }

    func save(_ draft: Entry, replacing previous: Entry?) throws {
        var entry = draft
        entry.text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(entry.text) else { throw Problem("请输入 1 到 300 字的记忆。") }
        guard items.first(where: { $0.id == entry.id }) == previous, previous == nil || previous?.id == entry.id else {
            throw Problem("这条记忆已经更改，请重新打开。")
        }
        entry.updated = Date()
        try commit([entry] + items.filter { $0.id != entry.id })
    }

    func remove(_ item: Entry) throws {
        guard items.contains(item) else { throw Problem("这条记忆已经更改。") }
        try commit(items.filter { $0.id != item.id })
    }

    func read(_ args: NowDotWire.Object) throws -> NowDotWire.Object {
        guard !unavailable, try bytes() == original else { throw Problem("请在个人记忆中重新载入。") }
        let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let count = args["limit"] as? Int ?? 16, offset = args["offset"] as? Int ?? 0
        guard query.count <= 100, (1...32).contains(count), (0...50000).contains(offset) else {
            throw Problem("请检查记忆查询条件。")
        }
        let rows = items.filter {
            $0.enabled && (query.isEmpty || $0.text.localizedStandardContains(query) ||
                            $0.kind.rawValue.localizedStandardContains(query))
        }
        let fmt = ISO8601DateFormatter()
        let result = rows.dropFirst(offset).prefix(count).map {
            ["id": $0.id.uuidString, "category": $0.kind.rawValue, "text": $0.text, "updated": fmt.string(from: $0.updated)]
        }
        var output: NowDotWire.Object = ["version": 1, "items": result]
        if rows.count > offset + result.count { output["next_offset"] = offset + result.count }
        return output
    }
}

@MainActor
struct NowDotMemoryPanel: View {
    @ObservedObject var memory: NowDotMemory
    @Environment(\.dismiss) private var dismiss
    @State private var editing: NowDotMemory.Entry?
    @State private var removing: NowDotMemory.Entry?
    @State private var warning: String?
    @State private var query = ""
    private var visible: [NowDotMemory.Entry] {
        memory.items.filter { query.isEmpty || $0.text.localizedStandardContains(query) ||
            $0.kind.rawValue.localizedStandardContains(query) }
    }
    private func apply(_ action: () throws -> Void) {
        do { try action(); warning = nil }
        catch { warning = (error as? NowDotRegistration.Problem)?.text ?? "未能保存更改，请检查文件权限。" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("AI 个人记忆").font(.title2.bold())
                Spacer()
                Button("添加记忆") { editing = .init() }
                    .keyboardShortcut("n", modifiers: [.command]).disabled(memory.unavailable)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("写下希望 AI 长期了解的事。仅保存在这台 Mac，换模型后可继续使用。只有获准的应用能读取启用的条目。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if memory.unavailable || warning != nil {
                HStack {
                    Text(warning ?? "文件无法读取，已停止共享。原文件未改动。").foregroundStyle(.orange)
                    Spacer()
                    Button("重新载入") { memory.reload(); warning = nil }
                }
            }
            if !memory.items.isEmpty {
                TextField("搜索内容或类别", text: $query).accessibilityLabel("搜索个人记忆")
            }
            if memory.unavailable {
                Spacer()
            } else if visible.isEmpty {
                VStack(spacing: 9) {
                    Text(query.isEmpty ? "还没有个人记忆" : "没有匹配的记忆").font(.headline)
                    if query.isEmpty {
                        Text("例如，回答问题时请先说结论，再说理由。").foregroundStyle(.secondary)
                        Button("添加第一条记忆") { editing = .init() }.disabled(memory.unavailable)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visible) { row in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(row.kind.rawValue).font(.callout.weight(.semibold))
                            Text(row.updated, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Toggle(row.enabled ? "已启用" : "已停用", isOn: Binding(get: { row.enabled }, set: { value in
                                var changed = row
                                changed.enabled = value
                                apply { try memory.save(changed, replacing: row) }
                            })).toggleStyle(.switch).controlSize(.small)
                                .accessibilityLabel("允许读取，" + String(row.text.prefix(24)))
                            Button("编辑") { editing = row }.accessibilityLabel("编辑，" + String(row.text.prefix(24)))
                            Button("删除", role: .destructive) { removing = row }
                                .accessibilityLabel("删除，" + String(row.text.prefix(24)))
                        }.buttonStyle(.borderless)
                        Text(row.text).font(.system(size: 14)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 7)
                }.listStyle(.inset)
            }
            Text("请勿填写密码或密钥。停用和删除会影响后续读取，已经交给其他应用的内容无法收回。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 496, height: 495)
        .onAppear { memory.reload() }
        .onExitCommand { dismiss() }
        .sheet(item: $editing) { item in
            NowDotMemoryEditor(memory: memory, draft: item, previous: memory.items.first { $0.id == item.id })
        }
        .alert("删除这条记忆？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { row in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { apply { try memory.remove(row) } }
        } message: { row in Text(String(row.text.prefix(80))) }
    }
}

@MainActor
struct NowDotMemoryEditor: View {
    @ObservedObject var memory: NowDotMemory
    @State var draft: NowDotMemory.Entry
    let previous: NowDotMemory.Entry?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var warning: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(previous == nil ? "添加记忆" : "编辑记忆").font(.title2.bold())
            Picker("类别", selection: $draft.kind) {
                ForEach(NowDotMemory.Entry.Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
            }
            TextField("你希望 AI 记住什么？", text: $draft.text, axis: .vertical)
                .lineLimit(4...7).textFieldStyle(.roundedBorder).focused($focused)
                .accessibilityLabel("记忆内容")
            HStack {
                Toggle("允许已授权的应用读取", isOn: $draft.enabled)
                Spacer()
                Text("\(draft.text.count) / 300").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let warning { Text(warning).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try memory.save(draft, replacing: previous); dismiss() }
                    catch { warning = (error as? NowDotRegistration.Problem)?.text ?? "未能保存，请稍后重试。" }
                }.keyboardShortcut(.defaultAction)
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              draft.text.count > NowDotMemory.maximum || draft == previous)
            }
        }.padding(20).frame(width: 420).onAppear { focused = true }
    }
}
