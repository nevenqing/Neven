import SwiftUI

/// A single reversible action, scoped to the current uncategorized list.
struct MacFilingButton: View {
    let selected: Bool
    let action: () -> Void
    @State private var gaze: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                AIEyes(size: 20, thinking: false, completion: nil, idleOffset: gaze)
                    .background {
                        if !reduceMotion {
                            LauncherPointer { gaze = $0 }
                                .frame(width: LauncherPointer.diameter, height: LauncherPointer.diameter)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                .onDisappear { gaze = .zero }
                        }
                    }
                Text(selected ? "分类所选" : "智能分类")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SuishouTheme.ink)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(SuishouTheme.panel, in: Capsule())
            .overlay { Capsule().strokeBorder(SuishouTheme.line) }
            .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(WorkspaceControlStyle(cornerRadius: 18))
        .accessibilityIdentifier("macSmartFiling")
        .accessibilityHint("预览分类建议，确认后再应用")
        .help("预览分类建议，确认后再应用")
    }
}

/// Only the preview and sidebar edge tracking observe every mouse event.
final class RecordDragPointer: ObservableObject {
    @Published var point: CGPoint = .zero
}

struct RecordDragPreview: View {
    @ObservedObject var pointer: RecordDragPointer
    let category: CaptureCategory
    let title: String
    let workspace: CGRect
    let folder: CGRect?

    var body: some View {
        let width = min(220, workspace.width - 16)
        // Keep the highlighted folder, including its name and count, unobscured.
        let x = min(max(8, (folder?.maxX ?? pointer.point.x) - workspace.minX + 12), workspace.width - width - 8)
        let top = folder.map { $0.midY - 14 } ?? (pointer.point.y + 10)
        let y = min(max(8, top - workspace.minY), workspace.height - 36)
        category.moduleGlyph.label(title, size: 15)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(width: width, height: 28, alignment: .leading)
            .background(SuishouTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(SuishouTheme.line) }
            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
            .offset(x: x, y: y)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
