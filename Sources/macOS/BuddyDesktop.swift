import AppKit
import SQLite3

enum BuddyDesktop {
    static let marker = "workbuddy"
    static let newChat = CodexDestination(threadID: nil, title: "新建对话", directory: "", projectID: marker)
    static func recent(database: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy/workbuddy.db")) -> [CodexDestination]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        let query = """
        WITH visible AS (
          SELECT id, coalesce(nullif(trim(custom_title),''),trim(title)) AS label,
                 coalesce(last_activity_at,updated_at) AS last, pin_order
          FROM sessions WHERE deleted_at IS NULL AND status <> 'archived'
          AND coalesce(is_background_automation,0)=0
          AND coalesce(visibility,'') NOT IN ('hidden','private')
          AND (SELECT count(distinct user_id) FROM sessions WHERE deleted_at IS NULL)=1
        )
        SELECT id,label,pin_order FROM visible WHERE length(label)>0
        AND label IN (SELECT label FROM visible GROUP BY label HAVING count(*)=1)
        ORDER BY last DESC LIMIT 40
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,query,-1,&stmt,nil) == SQLITE_OK else { return nil }
        var result = [CodexDestination]()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(stmt,0), let title = sqlite3_column_text(stmt,1) else { continue }
            let id = String(cString: raw)
            guard UUID(uuidString:id) != nil else { continue }
            result.append(.init(threadID:id,title:String(cString:title),directory:sqlite3_column_type(stmt,2) == SQLITE_NULL ? "最近使用" : "已置顶",projectID:marker))
        }
        return result
    }

    static func ranked(_ items: [CodexDestination], topic: String?, category: String, title: String, defaults: UserDefaults = .standard) -> [CodexDestination] {
        let prior = topic.flatMap { defaults.string(forKey: "buddy.last." + $0) }
        let best = items.first { $0.threadID == prior } ?? items.first {
            (category != "未分类" && category.count >= 2 && $0.title.localizedStandardContains(category)) ||
            (title.count >= 3 && $0.title.localizedStandardContains(title))
        }
        var list = Array(items.prefix(4))
        if let best {
            list.removeAll { $0 == best }
            let first = CodexDestination(threadID:best.threadID,title:best.title,directory:"推荐",projectID:marker)
            list.insert(first,at:0)
        }
        return Array(list.prefix(4))
    }

    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func read<T>(_ node: AXUIElement, _ key: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success else { return nil }
        return value as? T
    }
    private static func name(_ node: AXUIElement) -> String {
        let title: String = read(node,kAXTitleAttribute) ?? ""
        let label: String = read(node,kAXDescriptionAttribute) ?? ""
        return title.isEmpty ? label : title
    }
    private static func normalized(_ value: String) -> String {
        value.filter { !$0.isWhitespace && $0 != "\u{feff}" && $0 != "\u{200b}" }
    }
    private struct Controls {
        let editor: AXUIElement

    }
    private static func controls(_ app: AXUIElement, destination: CodexDestination) -> Controls? {
        guard let win: AXUIElement = read(app,kAXFocusedWindowAttribute) else { return nil }
        var stack = [win], editors = [AXUIElement]()
        var home = false, conversation = false, header = false
        var remaining = 2500
        while let node = stack.popLast(), remaining > 0 {
            remaining -= 1
            let role: String = read(node,kAXRoleAttribute) ?? ""
            if role == "AXTextArea" { editors.append(node); continue }
            if role == "AXHeading", name(node).contains("WorkBuddy") { home = true }
            if role == "AXButton" {
                let label = name(node)

                if label == "对话内搜索" {
                    conversation = true
                    if let parent: AXUIElement = read(node,kAXParentAttribute),
                       let children: [AXUIElement] = read(parent,kAXChildrenAttribute) {
                        header = children.contains { child in
                            let text: String = read(child,kAXValueAttribute) ?? ""
                            return text == destination.title
                        }
                    }
                }
                continue
            }
            if role == "AXStaticText" || role == "AXImage" { continue }
            if let children: [AXUIElement] = read(node,kAXChildrenAttribute) { stack.append(contentsOf:children.reversed()) }
        }
        guard editors.count == 1, destination.threadID == nil ? home && !conversation : header else { return nil }
        return Controls(editor:editors[0])
    }

    // The only write is insertion at the end of a verified editor. Never
    // replace a selection, press Return, click Send, or paste into another app.
    @MainActor static func prefill(_ prompt: String, to destination: CodexDestination,
                                   valid: () -> Bool) async throws {
        let buddy = destination.projectID == marker
        let url: URL
        let app: URL
        let unavailable = Issue("无法确认目标输入框，草稿已保留。")
        if buddy {
            guard let installed = AIInstallations.scan().workBuddy else { throw unavailable }
            app = installed
            if let id = destination.threadID {
                guard recent()?.contains(where: { $0.threadID == id && $0.title == destination.title }) == true,
                      let link = URL(string: "workbuddy://chat/" + id) else { throw unavailable }
                url = link
            } else { url = URL(string: "workbuddy://home")! }
        } else {
            guard let link = destination.threadURL,
                  let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else { throw unavailable }
            url = link
            app = installed
        }
        guard valid(), AXIsProcessTrusted() else { throw unavailable }
        let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
        guard running.bundleIdentifier == (buddy ? "com.tencent.workbuddy.mac" : "com.openai.codex") else { throw unavailable }
        let root = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        AXUIElementSetAttributeValue(root,"AXManualAccessibility" as CFString,kCFBooleanTrue)
        func editor() -> AXUIElement? {
            if buddy { return controls(root, destination: destination)?.editor }
            guard let win: AXUIElement = read(root, kAXFocusedWindowAttribute),
                  let field: AXUIElement = read(root, kAXFocusedUIElementAttribute),
                  read(field, kAXRoleAttribute) as String? == "AXTextArea",
                  let id = destination.threadID else { return nil }
            // The conversation title alone is not unique in Codex.
            var current = field
            for _ in 0..<24 {
                let doc: String? = read(current, kAXDocumentAttribute)
                if let doc, URL(string: doc)?.lastPathComponent == id { return field }
                guard !CFEqual(current, win), let parent: AXUIElement = read(current, kAXParentAttribute) else { break }
                current = parent
            }
            return nil
        }
        for attempt in 0..<7 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 430 : 180))
            guard valid(), running.isActive else { throw unavailable }
            guard let field = editor(), let before: String = read(field,kAXValueAttribute) else { continue }
            AXUIElementSetAttributeValue(field,kAXFocusedAttribute as CFString,kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(80))
            guard valid(), running.isActive, let checked = editor(), CFEqual(checked,field),
                  read(field,kAXFocusedAttribute) == true, read(field,kAXValueAttribute) == before else { throw unavailable }
            var range = CFRange(location: before.utf16.count, length: 0)
            guard let caret = AXValueCreate(.cfRange, &range),
                  AXUIElementSetAttributeValue(field,kAXSelectedTextRangeAttribute as CFString,caret) == .success,
                  let actual: AXValue = read(field,kAXSelectedTextRangeAttribute),
                  AXValueGetValue(actual,.cfRange,&range), range.length == 0, range.location == before.utf16.count,
                  read(field,kAXValueAttribute) == before, valid(), running.isActive else { throw unavailable }
            let addition = (normalized(before).isEmpty ? "" : "\n\n") + prompt
            guard AXUIElementSetAttributeValue(field,kAXSelectedTextAttribute as CFString,addition as CFString) == .success else { throw unavailable }
            try await Task.sleep(for:.milliseconds(240))
            guard let after: String = read(field,kAXValueAttribute),
                  normalized(after) == normalized(before + addition) else { throw unavailable }
            return
        }
        throw unavailable
    }
}
