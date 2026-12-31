import AppKit
import SwiftUI

@MainActor
enum SuishouBrand {
    nonisolated static let name = "括号清单"
    static func asset(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand")
            .flatMap(NSImage.init(contentsOf:))
    }
    static let mark = image(side: 22, template: false)
    static let menuMark = image(side: 18, template: true)

    private static func image(side: CGFloat, template: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            BrandMarkArt.draw(in: context, rect: rect, dark: dark, template: template)
            return true
        }
        image.cacheMode = .never
        image.isTemplate = template
        image.accessibilityDescription = name
        return image
    }
}

enum SuishouTheme {
    static let paper = adaptive(0xfdfcf9, 0x1c1c1d)
    static let rail = adaptive(0xefefeb, 0x181819)
    static let selection = adaptive(0xeaeaea, 0x2e2e2e)
    static let sidebar = adaptive(0xf7f7f4, 0x202022)
    static let panel = adaptive(0xffffff, 0x2b2c30)
    static let field = adaptive(0xf3f2ee, 0x262627)
    static let ink = adaptive(0x1c1d21, 0xf2f1ed)
    static let muted = adaptive(0x737571, 0xaaa9a6)
    static let line = adaptive(0xe5e4df, 0x343436)
    static let accent = adaptive(0x4263eb, 0x8ba6ff)
    static let onAccent = adaptive(0xffffff, 0x1c1c1d)
    static let accentWash = adaptive(0xeaecef, 0x323438)
    static let task = accent
    static let quote = adaptive(0x6b6b6b, 0xadadb2)
    static let thought = adaptive(0x6b6b6b, 0xadadb2)
    static let article = accent
    static let overdue = adaptive(0xd23731, 0xff918b)

    // Shared hierarchy for the navigation, record list and detail panes.
    static let sidebarHeading = Font.system(size: 15, weight: .semibold)
    static let listHeading = Font.system(size: 18, weight: .semibold)
    static let sectionHeading = Font.system(size: 13, weight: .semibold)
    static let rowTitle = Font.system(size: 14)
    static let workspaceCategorySelection = adaptive(0xedece7, 0x2b2b2d)
    static let workspaceRecordSelection = adaptive(0xe4e9f1, 0x343a46)
    static let workspaceHover = adaptive(0xf1f0ec, 0x262627)
    static let workspaceEntry = adaptive(0xf3f2ef, 0x252526)
    static let workspaceSeparator = adaptive(0xe9e8e2, 0x313133)
    static let workspaceSecondaryText = adaptive(0x676963, 0xb7b5ae)
    static let workspaceUpcoming = adaptive(0x4263eb, 0x89a6ff)
    static let workspaceReview = adaptive(0x13745f, 0x74d8b7)
    static let railIcon = adaptive(0x696b69, 0xb3b3ae)
    static let railActive = adaptive(0x191b21, 0xf9f8f6)
    static let completionUndo = adaptive(0x865500, 0xffc052)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: 1
            )
        })
    }
}

/// Reserve the entire hit area, including the quiet space around an icon.
struct WorkspaceControlStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        WorkspaceControl(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct WorkspaceControl: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                // Overlay keeps feedback visible even on labels with their own fill.
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.12 : hovered ? 0.06 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onHover { hovered = $0 }
        }
    }
}

// The borderless AppKit menu re-tints template images and changes their optical
// bounds. Keep the native Menu behavior while sharing normal button geometry.
private struct WorkspaceIconMenu: ViewModifier {
    var active: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(WorkspaceControlStyle())
            .fixedSize()
            .foregroundStyle(active || hovering ? SuishouTheme.workspaceUpcoming : SuishouTheme.workspaceSecondaryText)
            .onHover { hovering = $0 }
    }
}

extension View {
    func workspaceIconMenu(active: Bool = false) -> some View {
        modifier(WorkspaceIconMenu(active: active))
    }
}

/// Limit animation to the highlight. Row text and the editor should never move with the pointer.
struct WorkspaceRowHighlight: View {
    let selected: Bool
    let hovered: Bool
    var selectionColor: Color = SuishouTheme.workspaceRecordSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? selectionColor : hovered ? SuishouTheme.workspaceHover : .clear)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The same outline in the list and inspector. The parent sets the larger click target.
struct WorkspaceTaskMark: View {
    let completed: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let box = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        ZStack {
            box.strokeBorder(hovering ? SuishouTheme.accent : SuishouTheme.muted.opacity(0.78), lineWidth: 1.35)
                .opacity(completed ? 0 : 1)
            box.fill(SuishouTheme.accent).opacity(completed ? 1 : 0)
            TaskCheckStroke().stroke(SuishouTheme.accent,
                                     style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .opacity(hovering && !completed ? 0.6 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
            TaskCheckStroke().trim(from: 0, to: completed ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: completed)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: completed)
        .frame(width: 15, height: 15)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityHidden(true)
    }
}

/// Fixed optical bounds keep differently proportioned SF Symbols on the same vertical axis.
struct WorkspaceRailIcon: View {
    static let side: CGFloat = 38
    static let radius: CGFloat = 11
    let symbol: String
    let module: NevenModule?
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let module {
                module.glyph(22, selected: active)
            } else {
                NevenActionIcon.named(symbol, size: 22).font(.system(size: 17, weight: .medium))
            }
        }
            .foregroundStyle(active ? SuishouTheme.railActive : SuishouTheme.railIcon)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
            .frame(width: Self.side, height: Self.side)
            .contentShape(Rectangle())
    }
}
