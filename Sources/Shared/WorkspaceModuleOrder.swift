import SwiftUI

extension InboxSmartFilter {
    var sidebarIcon: SidebarIcon {
        switch self {
        case .taskAll, .ideaAll, .memoAll, .collectionAll: .module(category.moduleGlyph)
        case .taskToday, .ideaToday, .collectionToday: .today
        case .ideaYesterday, .collectionYesterday: .yesterday
        case .taskTomorrow: .sunrise
        case .taskNextSeven: .week(forward: true)
        case .memoWeek, .collectionWeek: .week(forward: false)
        case .memoMonth, .collectionMonth: .month
        case .taskUndated: .undated
        case .taskCompleted: .completed
        case .taskOverdue: .overdue
        case .ideaUnsorted, .taskUnsorted, .collectionUnsorted: .tray
        case .collectionWeb: .web
        case .collectionImage: .photo
        case .collectionFile: .file
        }
    }
}

enum WorkspaceModuleOrder {
    static func resolve(_ saved: String, defaults: [String]) -> [String] {
        var remaining = Set(defaults)
        let preferred = saved.split(separator: ",").map(String.init)
        return (preferred + defaults).filter { remaining.remove($0) != nil }
    }

    static func move(_ source: String, onto target: String, saved: String, defaults: [String]) -> String? {
        var order = resolve(saved, defaults: defaults)
        guard source != target, let from = order.firstIndex(of: source),
              let to = order.firstIndex(of: target) else { return nil }
        order.remove(at: from)
        order.insert(source, at: to)
        return order.joined(separator: ",")
    }
}

struct WorkspaceModuleList<Content: View>: View {
    let axis: Axis
    let spacing: CGFloat
    @Binding var order: String
    let defaults: [String]
    @ViewBuilder let content: (String) -> Content

    @Namespace private var coordinateSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [String: CGRect] = [:]
    @GestureState private var drag: DragPosition?

    private struct DragPosition {
        let source: String
        let point: CGPoint
    }

    private var orderedIDs: [String] { WorkspaceModuleOrder.resolve(order, defaults: defaults) }
    private var targetID: String? { drag.flatMap { target(at: $0.point) } }

    var body: some View {
        let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
        layout {
            ForEach(orderedIDs, id: \.self) { id in
                content(id)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: ModuleFrames.self, value: [id: geometry.frame(in: .named(coordinateSpace))])
                        }
                    }
                    .opacity(drag?.source == id ? 0.55 : 1)
                    .overlay {
                        if drag?.source != id && targetID == id {
                            RoundedRectangle(cornerRadius: axis == .horizontal ? 28 : 9, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .simultaneousGesture(reorderGesture(for: id))
                    .accessibilityAction(named: Text("向前移动")) { moveBy(-1, id: id) }
                    .accessibilityAction(named: Text("向后移动")) { moveBy(1, id: id) }
            }
        }
        .coordinateSpace(name: coordinateSpace)
        .onPreferenceChange(ModuleFrames.self) { frames = $0 }
    }

    private func reorderGesture(for id: String) -> some Gesture {
        let movement = DragGesture(minimumDistance: 7, coordinateSpace: .named(coordinateSpace))
        #if os(iOS)
        return LongPressGesture(minimumDuration: 0.32, maximumDistance: 12)
            .sequenced(before: movement)
            .updating($drag) { phase, state, _ in
                if case .second(true, let position?) = phase {
                    state = DragPosition(source: id, point: position.location)
                }
            }
            .onEnded { phase in
                if case .second(true, let position?) = phase { endDrag(id, at: position.location) }
            }
        #else
        return movement
            .updating($drag) { position, state, _ in
                state = DragPosition(source: id, point: position.location)
            }
            .onEnded { endDrag(id, at: $0.location) }
        #endif
    }

    private func target(at point: CGPoint) -> String? {
        let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        guard bounds.contains(point) else { return nil }
        return orderedIDs.min { lhs, rhs in
            distance(from: frames[lhs], to: point) < distance(from: frames[rhs], to: point)
        }.flatMap { frames[$0] == nil ? nil : $0 }
    }

    private func distance(from frame: CGRect?, to point: CGPoint) -> CGFloat {
        guard let frame else { return .infinity }
        return axis == .horizontal ? abs(frame.midX - point.x) : abs(frame.midY - point.y)
    }

    private func endDrag(_ id: String, at point: CGPoint) {
        if let target = target(at: point) { move(id, onto: target) }
    }

    private func moveBy(_ offset: Int, id: String) {
        let items = orderedIDs
        guard let index = items.firstIndex(of: id), items.indices.contains(index + offset) else { return }
        move(id, onto: items[index + offset])
    }

    private func move(_ source: String, onto target: String) {
        guard let changed = WorkspaceModuleOrder.move(source, onto: target, saved: order, defaults: defaults) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { order = changed }
    }

    private struct ModuleFrames: PreferenceKey {
        static var defaultValue: [String: CGRect] { [:] }

        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
}
