import ApplicationServices
import Foundation

enum ClipboardPasteMenu {
    private static let editTitles: Set<String> = ["Edit", "编辑", "編輯"]
    private static let pasteTitles: Set<String> = ["Paste", "粘贴", "黏贴", "貼上", "黏貼", "粘貼"]

    static func item(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        guard let bar: AXUIElement = attribute(kAXMenuBarAttribute, of: app),
              let edit = children(of: bar).first(where: { hasTitle(in: editTitles, element: $0) }) else { return nil }
        let menus = children(of: edit).filter { hasRole(kAXMenuRole, element: $0) }
        let items = menus.flatMap { children(of: $0) }.filter(isPaste)
        guard items.count == 1, let item = items.first else { return nil }
        var itemPID: pid_t = 0
        return AXUIElementGetPid(item, &itemPID) == .success && itemPID == pid ? item : nil
    }

    static func isEnabled(_ item: AXUIElement) -> Bool {
        let enabled: NSNumber? = attribute(kAXEnabledAttribute, of: item)
        return enabled?.boolValue == true
    }

    private static func isPaste(_ item: AXUIElement) -> Bool {
        guard hasRole(kAXMenuItemRole, element: item), hasTitle(in: pasteTitles, element: item),
              let key: String = attribute(kAXMenuItemCmdCharAttribute, of: item),
              let modifiers: NSNumber = attribute(kAXMenuItemCmdModifiersAttribute, of: item) else { return false }
        // AX menu shortcuts use a zero modifier mask for Command alone.
        return key.caseInsensitiveCompare("v") == .orderedSame && modifiers.intValue == 0
    }

    private static func hasRole(_ role: String, element: AXUIElement) -> Bool {
        let actual: String? = attribute(kAXRoleAttribute, of: element)
        return actual == role
    }

    private static func hasTitle(in titles: Set<String>, element: AXUIElement) -> Bool {
        guard let title: String = attribute(kAXTitleAttribute, of: element) else { return false }
        return titles.contains(title)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: element) ?? []
    }

    private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
