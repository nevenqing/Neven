import SwiftUI

/// Describe the actual action before release. In particular, a new conversation
/// receives an editable draft, whereas an existing conversation receives a turn.
struct CodexDropLabel: Equatable {
    let title: String
    let release: String
    let detail: String

    init(_ request: CodexTaskRequest) {
        if let receipt = request.revealReceipt {
            title = "查看 Codex 对话"
            release = "松手查看对话"
            detail = receipt.destination.title
        } else if let destination = request.directDestination {
            if destination.threadID == nil {
                title = "新建 Codex 草稿"
                release = "松手打开草稿"
                detail = destination.directory.isEmpty ? "新对话" : URL(fileURLWithPath: destination.directory).lastPathComponent
            } else {
                title = "交给 Codex"
                release = "松手发送到 Codex"
                detail = destination.title
            }
        } else {
            title = "交给 Codex"
            release = "松手打开选项"
            if request.record.attachment != nil {
                detail = "确认对话与附件"
            } else {
                detail = "选择 Codex 对话"
            }
        }
    }
}

struct MacInsightLauncher: View {
    let hint: String
    let action: () -> Void
    var drop: CodexDropLabel? = nil
    var targeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let side: CGFloat = 42
    static let landingSize = CGSize(width: 194, height: 54)

    // Only the original button is measured. Neither the animated expansion
    // nor the hover highlight can move the target out from under the cursor.
    static func landingFrame(at anchor: CGRect) -> CGRect {
        guard !anchor.isEmpty else { return .zero }
        return CGRect(x: anchor.maxX - landingSize.width, y: anchor.maxY - landingSize.height,
                      width: landingSize.width, height: landingSize.height)
    }

    static func accepts(_ point: CGPoint, at anchor: CGRect) -> Bool {
        let frame = landingFrame(at: anchor)
        return frame.contains(point) && Capsule(style: .circular).path(in: frame).contains(point)
    }

    var body: some View {
        let expanded = drop != nil
        let size = expanded ? Self.landingSize : CGSize(width: Self.side, height: Self.side)
        let blue = SuishouTheme.workspaceUpcoming
        let active = targeted && expanded
        let shape = Capsule(style: .circular)
        Button(action: action) {
            ZStack(alignment: .trailing) {
                shape.fill(expanded ? blue.opacity(0.4) : SuishouTheme.line)
                shape.fill(SuishouTheme.panel).padding(1)
                shape.fill(LinearGradient(colors: [Color(red: 0.21, green: 0.36, blue: 0.86),
                                                        Color(red: 0.32, green: 0.28, blue: 0.82)],
                                                startPoint: .leading, endPoint: .trailing))
                    .opacity(active ? 1 : 0)
                if let drop {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(active ? drop.release : drop.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(active ? .white : SuishouTheme.ink)
                        Text(drop.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(active ? .white.opacity(0.9) : SuishouTheme.workspaceSecondaryText)
                    }
                    .lineLimit(1)
                    .frame(width: Self.landingSize.width - 68, alignment: .leading)
                    .padding(.trailing, 48)
                    .transition(.opacity)
                }
                NevenActionIcon.ai.image(23)
                    .foregroundStyle(active ? .white : blue)
                    .rotationEffect(.degrees(active && !reduceMotion ? -10 : 0))
                    .scaleEffect(active && !reduceMotion ? 1.13 : 1)
                    .frame(width: expanded ? 52 : Self.side)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .shadow(color: expanded ? blue.opacity(active ? 0.33 : 0.17) : .black.opacity(0.14),
                    radius: active ? 13 : 8, y: active ? 5 : 3)
            .scaleEffect(active && !reduceMotion ? 1.035 : 1, anchor: .bottomTrailing)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(width: Self.side, height: Self.side, alignment: .bottomTrailing)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: expanded)
        .animation(reduceMotion ? nil : .spring(duration: 0.21, bounce: 0.12), value: active)
        .sensoryFeedback(.alignment, trigger: active) { _, entered in entered && !reduceMotion }
        .accessibilityIdentifier("workspaceAILauncher")
        .accessibilityLabel("Neven AI")
        .accessibilityHint(hint)
        .help(hint)
    }
}

/// Only the preview and sidebar edge tracking observe every mouse event. The workspace updates
/// when a different row, folder or the AI target becomes active.
final class RecordDragPointer: ObservableObject {
    @Published var point: CGPoint = .zero
}

struct RecordDragPreview: View {
    @ObservedObject var pointer: RecordDragPointer
    let category: CaptureCategory
    let title: String
    let workspace: CGRect
    let folder: CGRect?
    let landing: CGRect
    let targeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = min(220, workspace.width - 16)
        // Keep the highlighted folder, including its name and count, unobscured.
        let x = min(max(8, (folder?.maxX ?? pointer.point.x) - workspace.minX + 12), workspace.width - width - 8)
        let top = folder.map { $0.midY - 14 } ?? (pointer.point.y + 10)
        let y = min(max(8, top - workspace.minY), workspace.height - 36)
        let overlaps = !landing.isEmpty && CGRect(x: workspace.minX + x, y: workspace.minY + y,
                                                  width: width, height: 28).intersects(landing.insetBy(dx: -6, dy: -6))
        let above = landing.minY - workspace.minY - 38
        category.moduleGlyph.label(title, size: 15)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(width: width, height: 28, alignment: .leading)
            .background(SuishouTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(SuishouTheme.line) }
            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
            .scaleEffect(targeted && !reduceMotion ? 0.88 : 1, anchor: .bottomTrailing)
            .offset(x: targeted ? landing.maxX - workspace.minX - width : x,
                    y: targeted || overlaps ? above : y)
            .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.1), value: targeted)
            .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.1), value: targeted || overlaps)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
