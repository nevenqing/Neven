import Foundation
import UniformTypeIdentifiers

struct NowDotDiaryLine {
    let day: String, section: String, time: String, text: String
}

/// All mutations go through the app's live store, including undo, conflict detection and sync.
@MainActor
final class NowDotRecords {
    typealias Object = NowDotWire.Object
    typealias Problem = NowDotRegistration.Problem
    let store: CaptureStore
    let folders: InboxClassificationStore
    let defaults: UserDefaults
    let memory: NowDotMemory
    var diary: () -> [NowDotDiaryLine] = { [] }
    var flush: (UUID, @escaping (Bool) -> Void) -> Void = { _, done in done(true) }

    init(store: CaptureStore, folders: InboxClassificationStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.folders = folders
        self.defaults = defaults
        self.memory = NowDotMemory(directory: store.localDirectory)
    }

    private func kind(_ category: CaptureCategory) -> String {
        switch category {
        case .idea, .memo: "note"
        case .task: "task"
        case .collection: "bookmark"
        }
    }
    private func category(_ name: String) throws -> CaptureCategory {
        guard let value = CaptureCategory.filingDestinations.first(where: { kind($0) == name }) else {
            throw Problem("请选择 note、task 或 bookmark。")
        }
        return value
    }
    private func required(_ args: Object, _ key: String, max: Int = 200) throws -> String {
        guard let value = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty, value.count <= max
        else { throw Problem("缺少或超长的参数 " + key) }
        return value
    }
    private func date(_ input: String, clock: Bool = false) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = clock && input.count == 16 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        guard let date = formatter.date(from: input), formatter.string(from: date) == input else {
            throw Problem("日期格式应为 yyyy-MM-dd，任务可带 HH:mm。")
        }
        return date
    }
    private let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()
    private func revision(_ row: Capture) -> String {
        String(row.updatedAt.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + "-" + (folders.topicID(for: row) ?? "")
    }
    private func text(_ row: Capture) -> String {
        if row.category == .task { return Capture.memoEditorText(title: row.taskDisplayTitle, body: row.taskMarkdown ?? "") }
        return row.unifiedNoteText
    }
    private func summary(_ row: Capture, access: NowDotAccess, offset: Int? = nil) -> Object {
        let id = row.id.uuidString
        var result: Object = [
            "id": id, "link": "nowdot://record/" + id, "kind": kind(row.category),
            "revision": revision(row), "created": iso.string(from: row.createdAt),
            "source": row.origin?.source ?? "", "method": row.origin?.method ?? "",
        ]
        let content = text(row)
        result["preview"] = String(content.prefix(180))
        if let offset {
            let slice = content.dropFirst(offset).prefix(16000)
            result["text"] = String(slice)
            if slice.endIndex < content.endIndex { result["next_offset"] = offset + slice.count }
        }
        if access.modules.contains(kind(row.category)) {
            let topic = folders.topicID(for: row)
            result["folder_id"] = topic ?? "unfiled"
            result["folder"] = topic.map { folders.title(in: row.category, selection: $0) } ?? "待分类"
        }
        if row.category == .task {
            result["completed"] = row.completed
            if let due = row.dueDate { result["due"] = iso.string(from: due) }
        }
        if let url = row.link, ["https", "http"].contains(url.scheme?.lowercased()) { result["url"] = url.absoluteString }
        if access.attachments {
            result["attachment_count"] = row.attachment?.count ?? 0
            if offset != nil, case .files(let urls) = row.attachment {
                result["attachments"] = urls.prefix(40).enumerated().map {
                    ["index": $0.offset, "name": $0.element.lastPathComponent] as Object
                }
            }
        }
        return result
    }

    private func topic(_ args: Object, category: CaptureCategory, access: NowDotAccess) throws -> String? {
        guard let id = args["folder_id"] as? String, id != "unfiled" else { return nil }
        guard access.modules.contains(kind(category)), folders.selectedTopic(in: category, selection: id) != nil else {
            throw Problem("分类不可用，请先查询已授权分类。")
        }
        return id
    }
    private func ownedKey(_ access: NowDotAccess) -> String { "nowdot.mcp.created." + NowDotWire.digest(access.secret) }
    func forget(_ access: NowDotAccess) {
        defaults.removeObject(forKey: ownedKey(access))
        defaults.removeObject(forKey: historyKey(access))
    }
    private func historyKey(_ access: NowDotAccess) -> String { "nowdot.mcp.reports." + NowDotWire.digest(access.secret) }
    private func search(_ args: Object, access: NowDotAccess, visible: (Capture) -> Bool) throws -> Object {
        let limit = args["limit"] as? Int ?? 12
        let offset = args["offset"] as? Int ?? 0
        let name = args["kind"] as? String
        let source = args["source"] as? String
        let topic = args["folder_id"] as? String
        let section = args["section"] as? String
        let status = args["status"] as? String
        let due = args["date_field"] as? String == "due"
        let first = args["from"] as? String
        let last = args["to"] as? String
        let start = try first.map { try date($0) } ?? Date.distantPast
        let end =
            try last.map { Calendar.current.date(byAdding: .day, value: 1, to: try date($0)) ?? .distantFuture }
            ?? Date.distantFuture
        guard start < end else { throw Problem("开始日期须早于或等于结束日期。") }
        let query = args["query"] as? String ?? ""
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard terms.count <= 12, query.count <= 300 else { throw Problem("请缩短查询条件。") }
        if name == "diary" && !access.modules.contains("diary") { throw Problem("日记尚未授权。") }
        var rows: [Object] = []
        var skipped = 0
        if name != "diary", section == nil {
            for row in store.records where visible(row) {
                if let name, kind(row.category) != name { continue }
                guard let stamp = due ? row.dueDate : row.createdAt, stamp >= start, stamp < end else { continue }
                if let status, row.category != .task || row.completed != (status == "done") { continue }
                if let source, row.origin?.source != source { continue }
                if let topic, !access.modules.contains(kind(row.category)) || (folders.topicID(for: row) ?? "unfiled") != topic
                {
                    continue
                }
                if !terms.isEmpty {
                    let content = text(row)
                    guard terms.allSatisfy({ content.localizedStandardContains($0) }) else { continue }
                }
                if skipped < offset {
                    skipped += 1
                    continue
                }
                rows.append(summary(row, access: access))
                if rows.count > limit { break }
            }
        }
        if rows.count <= limit, name == nil || name == "diary", access.modules.contains("diary"),
            status == nil, !due, source == nil, topic == nil
        {
            for line in diary() {
                if let first, line.day < first { continue }
                if let last, line.day > last { continue }
                if let section, section != line.section { continue }
                guard terms.allSatisfy({ line.text.localizedStandardContains($0) }) else { continue }
                if skipped < offset {
                    skipped += 1
                    continue
                }
                rows.append([
                    "kind": "diary", "day": line.day, "time": line.time, "section": line.section,
                    "text": String(line.text.prefix(1000)),
                ])
                if rows.count > limit { break }
            }
        }
        var result: Object = [
            "records": Array(rows.prefix(limit)), "read_scope": access.modules.sorted(),
            "scope_note": "仅限已授权模块及本连接新增的记录。", "timezone": TimeZone.current.identifier,
        ]
        if rows.count > limit { result["next_offset"] = offset + limit }
        return result
    }

    private func create(_ args: Object, client: NowDotClient, access: NowDotAccess) throws -> Object {
        guard access.create else { throw Problem("未允许新增记录。") }
        let category = try category(required(args, "kind"))
        let title = try required(args, "title", max: 512)
        let body = args["body"] as? String ?? ""
        let request = try required(args, "request_id")
        let folder = try topic(args, category: category, access: access)
        var url: URL?
        if let string = args["url"] as? String {
            guard let checked = CaptureClassifier.validWebURL(URL(string: string)) else { throw Problem("链接无效。") }
            url = checked
        }
        let input = args["due"] as? String
        let due = try input.map { try date($0, clock: true) }
        guard due == nil || category == .task, body.count <= 32000, !title.contains(where: \.isNewline) else {
            throw Problem("请检查标题、正文长度和任务日期。")
        }
        var owned = defaults.dictionary(forKey: ownedKey(access)) as? [String: String] ?? [:]
        let hash = NowDotWire.digest(request)
        let fingerprint = fingerprintFor(args)
        if let existing = owned.first(where: { $0.value.hasPrefix(hash + ":") }) {
            guard existing.value == hash + ":" + fingerprint,
                let row = store.records.first(where: { $0.id.uuidString == existing.key && $0.archivedTaskStatus == nil })
            else {
                throw Problem("请求已使用，记录可能已被删除或内容不一致。")
            }
            return NowDotWire.answer(summary(row, access: access))
        }
        let type = category == .task ? CaptureKind.task : (category == .idea ? .thought : .article)
        let precision: CaptureDeadlinePrecision? = input.map { $0.count == 10 ? .allDay : .time }
        guard
            let row = store.add(
                title, link: url, kindOverride: type, inferDueDate: false,
                fallbackDueDate: due, fallbackPrecision: precision, formattedBody: (title, body),
                topicID: folder, origin: .init(source: "mac", method: "mcp." + client.rawValue))
        else {
            throw Problem("记录未保存。")
        }
        owned[row.id.uuidString] = hash + ":" + fingerprint
        defaults.set(owned, forKey: ownedKey(access))
        guard folder == nil || folders.applyMobileTopics([row]) else { throw Problem("已保存到待分类，请重新选择分类。") }
        return NowDotWire.answer(summary(row, access: access))
    }

    private func fingerprintFor(_ args: Object) -> String {
        let data = try? JSONSerialization.data(withJSONObject: args, options: .sortedKeys)
        return NowDotWire.digest(String(decoding: data ?? Data(), as: UTF8.self))
    }

    private func report(_ args: Object, row: Capture, client: NowDotClient, access: NowDotAccess, owned: Bool) throws -> Object
    {
        guard row.category == .task, access.results else { throw Problem("未允许回传结果。") }
        let request = try required(args, "request_id")
        let ticket = args["receipt"] as? String
        if let ticket {
            guard access.accepts(ticket, id: row.id) else { throw Problem("回执与任务不匹配或已过期。") }
        } else if !owned && !(access.edit && access.modules.contains("task")) {
            throw Problem("需要这条任务的交接回执。")
        }
        let message = try required(args, "summary", max: 8000)
        let key = historyKey(access)
        var log = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        let digest = NowDotWire.digest(row.id.uuidString + "|" + (ticket ?? request))
        let summaryKey = digest + ":" + NowDotWire.digest(message)
        let already = log[summaryKey] != nil
        if !already && log.keys.contains(where: { $0.hasPrefix(digest + ":") }) {
            throw Problem("这次回执已经写入其他结果，未重复写入。")
        }
        if !already {
            guard !row.completed else { throw Problem("任务已完成，未修改。") }
            let result = "### " + client.rawValue + " · 执行结果\n\n" + message
            let current = row.taskMarkdown ?? ""
            if current != result && !current.hasSuffix("\n\n" + result) {
                guard store.setTaskMarkdown(current.isEmpty ? result : current + "\n\n" + result, for: row.id) else {
                    throw Problem("结果未保存，请重试。")
                }
            }
            log = log.filter { Date().timeIntervalSince1970 - $0.value < 30 * 86400 }
            log[summaryKey] = Date().timeIntervalSince1970
            defaults.set(log, forKey: key)
        }
        return NowDotWire.answer([
            "id": row.id.uuidString, "saved": true, "duplicate": already, "link": "nowdot://record/" + row.id.uuidString,
        ])
    }

    static let voiceReads: Set<String> = ["search_records", "get_record", "list_folders", "read_personal_memory"]

    func call(_ name: String, args: Object, client: NowDotClient, access: NowDotAccess) throws -> Object {
        if client == .jarvis && !Self.voiceReads.contains(name) {
            throw Problem("语音连接仅支持只读访问。")
        }
        if name == "read_personal_memory" {
            guard access.modules.contains("memory") else { throw Problem("个人记忆尚未授权。") }
            return NowDotWire.answer(try memory.read(args))
        }
        guard store.readableRecords != nil else { throw Problem("本地记录暂不可用。") }
        let owned = defaults.dictionary(forKey: ownedKey(access)) as? [String: String] ?? [:]
        func visible(_ row: Capture) -> Bool {
            row.archivedTaskStatus == nil
                && (access.modules.contains(kind(row.category)) || (access.create && owned[row.id.uuidString] != nil))
        }
        switch name {
        case "search_records": return NowDotWire.answer(try search(args, access: access, visible: visible))
        case "list_folders":
            var result: [Object] = []
            for category in CaptureCategory.filingDestinations where access.modules.contains(kind(category)) {
                if let target = args["kind"] as? String, target != kind(category) { continue }
                for section in folders.sections(in: category) {
                    for item in section.items where item.smart == nil {
                        result.append(["kind": kind(category), "section": section.name, "id": item.id, "name": item.name])
                    }
                }
            }
            return NowDotWire.answer(["folders": result])
        case "create_record": return try create(args, client: client, access: access)
        default: break
        }
        guard let id = UUID(uuidString: try required(args, "id")),
            let row = store.records.first(where: { $0.id == id }), row.archivedTaskStatus == nil,
            visible(row) || (name == "report_result" && access.accepts(args["receipt"] as? String ?? "", id: id))
        else { throw Problem("记录不可用或未授权。") }
        switch name {
        case "get_record":
            return NowDotWire.answer(summary(row, access: access, offset: args["offset"] as? Int ?? 0))
        case "read_attachment":
            guard access.attachments, let index = args["index"] as? Int else { throw Problem("未授权附件。") }
            return try attachment(row, index: index)
        case "report_result":
            return try report(args, row: row, client: client, access: access, owned: owned[id.uuidString] != nil)
        default: break
        }
        guard access.edit, access.modules.contains(kind(row.category)) else { throw Problem("未允许修改已有记录。") }
        guard args["revision"] as? String == revision(row) else { throw Problem("内容已更新，请重新读取，保留用户修改。") }
        var saved = false
        switch name {
        case "complete_task":
            guard row.category == .task, !row.completed else { throw Problem("任务不可完成。") }
            store.toggleCompleted(id, offerUndo: true)
            saved = store.records.first(where: { $0.id == id })?.completed == true
        case "file_record":
            saved = try folders.move(row, to: topic(args, category: row.category, access: access))
        case "append_text":
            let addition = try required(args, "text", max: 16000)
            func append(_ body: String) -> String { body.isEmpty ? addition : body + "\n\n" + addition }
            if row.category == .task {
                saved = store.setTaskMarkdown(append(row.taskMarkdown ?? ""), for: id)
            } else {
                var copy = row
                if let memo = row.quickMemoText {
                    copy.quickMemoText = append(memo)
                } else {
                    copy.noteMarkdown = append(row.noteBody)
                }
                saved = store.update(copy, preserveDueDate: true, preserveLink: true)
            }
        default: throw Problem("未知操作。")
        }
        guard saved, let current = store.records.first(where: { $0.id == id }) else { throw Problem("保存失败。") }
        return NowDotWire.answer(summary(current, access: access))
    }

    private func attachment(_ row: Capture, index: Int) throws -> Object {
        let error = Problem("仅支持本机已保存的文本和图片，最大 2 MB。")
        let data: Data
        let type: UTType
        switch row.attachment {
        case .image(let bytes) where index == 0:
            data = bytes
            type = bytes.starts(with: [0xff, 0xd8]) ? .jpeg : .png
        case .files(let files) where files.indices.contains(index):
            let file = files[index].resolvingSymlinksInPath().standardizedFileURL
            let home = store.localDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            guard file.isFileURL,
                ["Attachments/", "Imports/Feishu/", "Imports/Flomo/"].contains(where: { file.path.hasPrefix(home + "/" + $0) }),
                let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                info.isRegularFile == true, (info.fileSize ?? Int.max) <= 2_000_000,
                let format = UTType(filenameExtension: file.pathExtension),
                let bytes = try? Data(contentsOf: file)
            else { throw error }
            data = bytes
            type = format
        default: throw error
        }
        guard data.count <= 2_000_000 else { throw error }
        if [.png, .jpeg, .webP].contains(type), let mime = type.preferredMIMEType {
            return ["content": [["type": "image", "data": data.base64EncodedString(), "mimeType": mime]]]
        }
        guard type.conforms(to: .text), let text = String(data: data, encoding: .utf8), text.count <= 32000 else { throw error }
        return NowDotWire.answer(["text": text])
    }
}
