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
        let send: AXUIElement?
        var text: String { normalized(read(editor,kAXValueAttribute) ?? "") }
    }
    private static func controls(_ app: AXUIElement, destination: CodexDestination) -> Controls? {
        guard let win: AXUIElement = read(app,kAXFocusedWindowAttribute) else { return nil }
        var stack = [win], editors = [AXUIElement](), send: AXUIElement?
        var home = false, conversation = false, header = false
        var remaining = 2500
        while let node = stack.popLast(), remaining > 0 {
            remaining -= 1
            let role: String = read(node,kAXRoleAttribute) ?? ""
            if role == "AXTextArea" { editors.append(node); continue }
            if role == "AXHeading", name(node).contains("WorkBuddy") { home = true }
            if role == "AXButton" {
                let label = name(node)
                if label == "发送" { send = node }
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
        return Controls(editor:editors[0],send:send)
    }

    @MainActor static func deliver(_ prompt: String, to destination: CodexDestination) async throws {
        guard destination.projectID == marker, let app = AIInstallations.scan().workBuddy else { throw Issue("未找到 WorkBuddy。") }
        let url: URL
        if let id = destination.threadID {
            guard recent()?.contains(where: { $0.threadID == id && $0.title == destination.title }) == true,
                  let link = URL(string:"workbuddy://chat/" + id) else { throw Issue("对话已变化，请重新拖动。") }
            url = link
        } else { url = URL(string:"workbuddy://home")! }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let running = try await NSWorkspace.shared.open([url], withApplicationAt:app, configuration:config)
        guard running.bundleIdentifier == "com.tencent.workbuddy.mac" else { throw Issue("请先安装 WorkBuddy 桌面版。") }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary) else {
            throw Issue("已打开 WorkBuddy，尚未发送。请在系统设置 → 隐私与安全性 → 辅助功能中允许 NowDot，再重新拖动。")
        }
        let pid = running.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.3)
        AXUIElementSetAttributeValue(root,"AXManualAccessibility" as CFString,kCFBooleanTrue)
        for attempt in 0..<18 {
            try await Task.sleep(for:.milliseconds(attempt == 0 ? 500 : 260))
            guard running.isActive, let page = controls(root,destination:destination) else { continue }
            guard page.text.isEmpty else { throw Issue("目标对话已有草稿，已保留原文，未发送。") }
            guard page.send != nil, running.isActive else { continue }
            AXUIElementSetAttributeValue(page.editor,kAXFocusedAttribute as CFString,kCFBooleanTrue)
            try await Task.sleep(for:.milliseconds(120))
            guard running.isActive, page.text.isEmpty, read(page.editor,kAXFocusedAttribute) == true else { continue }
            // Chromium contenteditable fields can acknowledge AXSelectedText without an input event.
            AXUIElementSetAttributeValue(page.editor,kAXSelectedTextAttribute as CFString,prompt as CFString)
            try await Task.sleep(for:.milliseconds(250))
            if page.text.isEmpty, running.isActive, read(page.editor,kAXFocusedAttribute) == true {
                let board = NSPasteboard.general
                guard TaskClipboard.writeText(prompt, to:board) else { throw Issue("未能复制任务。") }
                for down in [true,false] {
                    let event = CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:down)
                    event?.flags = .maskCommand
                    event?.postToPid(pid)
                }
                try await Task.sleep(for:.milliseconds(450))
            }
            guard running.isActive, let filled = controls(root,destination:destination),
                  CFEqual(page.editor,filled.editor), filled.text == normalized(prompt),
                  let send = filled.send, read(send,kAXEnabledAttribute) == true else {
                throw Issue("未确认输入内容，请在 WorkBuddy 检查后发送。")
            }
            guard running.isActive, AXUIElementPerformAction(send,kAXPressAction as CFString) == .success else {
                throw Issue("发送状态未知，请在 WorkBuddy 核对。")
            }
            return
        }
        throw Issue("已打开 WorkBuddy，无法确认目标输入框，未发送。")
    }
}
