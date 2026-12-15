import SwiftUI

/// Module identity is independent of the system symbols for actions (finish, edit, etc.).
enum NevenModule: String, CaseIterable {
    case note = "NevenNote"
    case task = "NevenTask"
    case bookmark = "NevenBookmark"
    case diary = "NevenDiary"

    func asset(selected: Bool = false) -> String {
        rawValue + (selected ? "Selected" : "")
    }

    private var fallback: String {
        switch self {
        case .note: "note.text"
        case .task: "checkmark.circle"
        case .bookmark: "bookmark"
        case .diary: "book"
        }
    }

    #if os(macOS)
    @MainActor private static let images: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for module in allCases {
            for selected in [false, true] {
                let name = module.asset(selected: selected)
                if let image = SuishouBrand.asset(name) {
                    image.isTemplate = true
                    image.size = NSSize(width: 16, height: 16)
                    result[name] = image
                }
            }
        }
        return result
    }()

    @MainActor func menuImage(selected: Bool = false) -> NSImage {
        Self.images[asset(selected: selected)] ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil) ?? NSImage()
    }
    #endif

    @MainActor func image(selected: Bool = false) -> Image {
        #if os(macOS)
        Image(nsImage: menuImage(selected: selected)).renderingMode(.template)
        #else
        Image(asset(selected: selected)).renderingMode(.template)
        #endif
    }

    @MainActor func glyph(_ size: CGFloat, selected: Bool = false) -> some View {
        image(selected: selected).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor func label(_ title: String, size: CGFloat = 18) -> some View {
        Label { Text(title) } icon: { glyph(size) }
    }
}

extension CaptureCategory {
    var moduleGlyph: NevenModule {
        switch self {
        case .task: .task
        case .idea, .memo: .note
        case .collection: .bookmark
        }
    }
}
