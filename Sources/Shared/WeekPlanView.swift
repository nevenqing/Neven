import SwiftUI
import UniformTypeIdentifiers

// An internal drag cannot paste a task's contents into another app.
private struct WeekTaskDrag: Codable, Transferable {
    let id: UUID
    let revision: Date

    static let type = UTType(exportedAs: "com.neven.suishouinbox.week-task")
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type)
            .visibility(.ownProcess)
    }
}

private struct WeekSlot: Identifiable {
    let day: Date?
    let name: String
    let records: [Capture]
    var id: Date? { day }
}

struct WeekPlanView: View {
    @ObservedObject var store: CaptureStore
    let records: [Capture]
    @Binding var selectedDay: Date
    let topic: (Capture) -> InboxClassificationItem?
    let open: (Capture) -> Void
    let create: (Date) -> Void
    #if os(macOS)
    let menuActions: (Capture) -> [RecordMenuAction]
    let requestDeletion: (UUID) -> Void
    #elseif os(iOS)
    let now: Date
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private struct WeekUndo {
        let change: TaskPostponement
        let previousSelection: Date
        let destination: Date?
    }

    @State private var undo: WeekUndo?
    @State private var message = ""
    @State private var noticeID = UUID()
    @State private var expanded = Set<Date?>()
    @State private var landed: UUID?

    private var calendar: Calendar {
        var value = Calendar.current
        value.firstWeekday = 2
        return value
    }

    private var slots: [WeekSlot] {
        let cal = calendar
        guard let week = cal.dateInterval(of: .weekOfYear, for: selectedDay) else { return [] }
        let tasks = records.filter { record in
            guard record.kind == .task, record.archivedTaskStatus == nil else { return false }
            guard let due = record.dueDate else { return !record.completed }
            return due >= week.start && due < week.end
        }
        let groups = Dictionary(grouping: tasks) { $0.dueDate.map(cal.startOfDay(for:)) }
        let days = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        var result = days.enumerated().compactMap { i, name -> WeekSlot? in
            guard let day = cal.date(byAdding: .day, value: i, to: week.start) else { return nil }
            let ordered = (groups[day] ?? []).sorted {
                if $0.completed != $1.completed { return !$0.completed }
                return ($0.dueDate ?? day) < ($1.dueDate ?? day)
            }
            return WeekSlot(day: day, name: name, records: ordered)
        }
        result.append(.init(day: nil, name: "无日期", records: groups[nil] ?? []))
        return result
    }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.04) }

    var body: some View {
        let groups = slots
        VStack(spacing: 0) {
            #if os(iOS)
            if let start = groups.first?.day, let end = groups.dropLast().last?.day {
                weekHeader(start, end)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10, alignment: .top),
                                         count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    ForEach(groups) { group in card(group) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .background(PhonePalette.canvas)
            #else
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    VStack(spacing: 10) {
                        HStack(alignment: .top, spacing: 7) {
                            ForEach(groups.prefix(7)) { group in
                                card(group).frame(maxWidth: .infinity)
                            }
                        }
                        if let backlog = groups.last {
                            card(backlog)
                        }
                    }
                    .frame(width: max(7 * 113 + 42, proxy.size.width - 24))
                    .padding(12)
                }
            }
            #endif
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !message.isEmpty {
                notice.padding(.horizontal, 14)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
        #endif
        .task(id: noticeID) {
            guard !message.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(750))
                withAnimation(motion) { landed = nil }
                try await Task.sleep(for: .seconds(5))
                withAnimation(motion) { message = ""; undo = nil }
            } catch {}
        }
        .onChange(of: groups.first?.day) { expanded = []; notify("") }
        .onDisappear { notify("") }
    }

    private var notice: some View {
        HStack(spacing: 4) {
            Text(message).font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
            if let undo {
                Button {
                    withAnimation(motion) {
                        if store.undoPostponement(undo.change) {
                            if selectedDay == undo.destination { selectedDay = undo.previousSelection }
                            notify("")
                        } else {
                            notify("任务已更新，无法撤销")
                        }
                    }
                } label: {
                    Text("撤销").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 56, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("恢复这次移动前的日期")
            }
        }
        .transition(.identity)
    }

    #if os(iOS)
    private func weekHeader(_ start: Date, _ end: Date) -> some View {
        HStack(spacing: 0) {
            // Keep undo in the fixed header, outside the scroll view's hit area.
            if message.isEmpty {
                Text("\(dayText(start)) – \(dayText(end))")
                    .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                    .transition(.identity)
            } else {
                notice
            }
            Spacer(minLength: 2)
            Button { step(-1) } label: { NevenActionIcon.back.control() }
                .accessibilityLabel("上一周")
            Button("本周") { withAnimation(motion) { selectedDay = Date() } }.frame(minHeight: 44)
            Button { step(1) } label: { NevenActionIcon.forward.control() }
                .accessibilityLabel("下一周")
        }
        .padding(.leading, 16).padding(.trailing, 6).background(PhonePalette.canvas)
    }

    private func step(_ offset: Int) {
        if let date = calendar.date(byAdding: .weekOfYear, value: offset, to: selectedDay) {
            withAnimation(motion) { selectedDay = date }
        }
    }
    #endif

    private func dayText(_ date: Date) -> String {
        let cal = calendar
        let prefix = cal.isDate(date, equalTo: .now, toGranularity: .year) ? "" : "\(cal.component(.year, from: date))年"
        return "\(prefix)\(cal.component(.month, from: date))月\(cal.component(.day, from: date))日"
    }

    private func card(_ slot: WeekSlot) -> some View {
        #if os(macOS)
        let limit = slot.day == nil ? 8 : Int.max
        let minimum: CGFloat = slot.day == nil ? 94 : 154
        #else
        let limit = 3
        let minimum: CGFloat = 114
        #endif
        let count = expanded.contains(slot.day) ? slot.records.count : min(limit, slot.records.count)
        let selected = slot.day.map { calendar.isDate($0, inSameDayAs: selectedDay) } == true
        return WeekDropSurface(selected: selected, accept: { move($0, to: slot.day) }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2) {
                    if let day = slot.day {
                        Button { selectedDay = day } label: {
                            HStack(spacing: 4) {
                                Text(slot.name)
                                Text("\(calendar.component(.day, from: day))").monospacedDigit()
                                    .foregroundStyle(calendar.isDateInToday(day) ? Color.white : .secondary)
                                    .frame(minWidth: 24, minHeight: 24)
                                    .background(calendar.isDateInToday(day) ? Color.accentColor : .clear, in: Circle())
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .accessibilityLabel(dayText(day) + slot.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        Button { create(day) } label: {
                            NevenActionIcon.add.image(NevenActionIcon.menuSide).foregroundStyle(Color.accentColor)
                            #if os(iOS)
                                .frame(width: 44, height: 44)
                            #else
                                .frame(width: 24, height: 26)
                            #endif
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("添加\(slot.name)任务")
                        .accessibilityIdentifier("weekAdd-" + slot.name)
                    } else {
                        Text(slot.name)
                        Spacer()
                        SidebarIcon.undated.glyph(CGFloat(NevenActionIcon.menuSide), selected: false)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.weight(.semibold)).buttonStyle(.plain)
                Divider()
                if slot.records.isEmpty {
                    Text("拖到这里").font(.caption).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                } else {
                    #if os(macOS)
                    if slot.day == nil {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 6)]) {
                            rows(slot, count)
                        }
                    } else { rows(slot, count) }
                    #else
                    rows(slot, count)
                    #endif
                    if slot.records.count > limit {
                        Button(expanded.contains(slot.day) ? "收起" : "还有 \(slot.records.count - count) 项") {
                            withAnimation(motion) {
                                if !expanded.insert(slot.day).inserted { expanded.remove(slot.day) }
                            }
                        }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: minimum, alignment: .topLeading)
        }
    }

    private func rows(_ slot: WeekSlot, _ count: Int) -> some View {
        ForEach(slot.records.prefix(count)) { task in
            let item = topic(task)
            let tint = item?.appearance?.tint ?? Color.secondary
            let title = task.taskDisplayTitle
            let show = {
                if let day = slot.day { selectedDay = day }
                open(task)
            }
            let button = Button(action: show) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                        .lineLimit(2).strikethrough(task.completed)
                    HStack(spacing: 4) {
                        if let item, item.appearance?.isDefault == false {
                            SidebarIcon.topic(item.symbol).glyph(14, selected: false).foregroundStyle(tint)
                        }
                        if task.taskRecurrence != nil {
                            NevenActionIcon.recurrence.image(14).accessibilityLabel("重复任务")
                        }
                        let clock = task.deadlineSuffix.trimmingCharacters(in: .whitespaces)
                        if !clock.isEmpty {
                            #if os(iOS)
                            let style = PhonePalette.deadlineStyle(for: task, now: now, calendar: calendar)
                            Text(clock).monospacedDigit().layoutPriority(1)
                                .fontWeight(style.weight).foregroundStyle(style.color)
                            #else
                            Text(clock).monospacedDigit().layoutPriority(1)
                            #endif
                        }
                        if let item { Text(item.name).lineLimit(1) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6).padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(landed == task.id ? Color.accentColor.opacity(0.18) : tint.opacity(0.075),
                            in: RoundedRectangle(cornerRadius: 8))
                .opacity(task.completed ? 0.55 : 1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("weekTask-" + task.id.uuidString)
            .help(title)
            #if os(macOS)
            .recordContextMenu(id: task.id, menuActions(task), onDelete: requestDeletion)
            #endif
            if task.completed {
                button
            } else {
                let drag = WeekTaskDrag(id: task.id, revision: task.updatedAt)
                button.modifier(WeekMoveSource(drag: drag, show: show))
                .transition(.identity)
                .accessibilityHint("拖动到另一天改期")
                .accessibilityAction(named: "推迟一天") {
                    _ = move(drag, to: calendar.date(byAdding: .day, value: 1, to: slot.day ?? selectedDay))
                }
            }
        }
    }

    private func notify(_ text: String, undo: WeekUndo? = nil, id: UUID? = nil) {
        self.undo = undo
        message = text
        noticeID = UUID()
        landed = id
    }

    private func move(_ drag: WeekTaskDrag, to day: Date?) -> Bool {
        guard let record = records.first(where: { $0.id == drag.id }), record.updatedAt == drag.revision,
              !record.completed else { notify("任务已更新，请重新拖动"); return false }
        if day.map(calendar.startOfDay(for:)) == record.dueDate.map(calendar.startOfDay(for:)) { return false }
        if let rule = record.taskRecurrence {
            guard let day else { notify("重复任务需要保留日期"); return false }
            if let end = rule.endDate, calendar.compare(day, to: end, toGranularity: .day) == .orderedDescending {
                notify("超出重复任务的结束日期")
                return false
            }
        }
        return withAnimation(motion) {
            guard let token = store.moveWeekTask(drag.id, revision: drag.revision, to: day) else {
                notify("改期未保存，请重试")
                return false
            }
            let reversal = WeekUndo(change: token, previousSelection: selectedDay, destination: day)
            if let day { selectedDay = day }
            // records still represents the previous render here. Keep a newly
            // dropped row visible even when the target was folded.
            if let slot = slots.first(where: { $0.day == day }), slot.records.count >= 3 {
                expanded.insert(day)
            }
            notify(day.map { "已移至" + dayText($0) } ?? "已移至无日期", undo: reversal, id: drag.id)
            #if os(iOS)
            PhoneFeedback.confirm()
            #endif
            return true
        }
    }
}

private struct WeekDropSurface<Content: View>: View {
    let selected: Bool
    let accept: (WeekTaskDrag) -> Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        content()
            .padding(9)
            #if os(iOS)
            .background(PhonePalette.surface, in: shape)
            #else
            .background(SuishouTheme.paper, in: shape)
            #endif
            .background(.primary.opacity(0.04), in: shape)
            .overlay {
                shape.fill(Color.accentColor.opacity(targeted ? 0.09 : 0))
                    .overlay(shape.strokeBorder(targeted || selected ? Color.accentColor : .secondary.opacity(0.16),
                                                lineWidth: targeted ? 2 : 1))
                    .allowsHitTesting(false)
            }
            .scaleEffect(targeted && !reduceMotion ? 1.009 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: targeted)
            .contentShape(Rectangle())
            .onDrop(of: [WeekTaskDrag.type], delegate: WeekMoveDestination(targeted: $targeted, accept: accept))
    }
}

private struct WeekMoveSource: ViewModifier {
    let drag: WeekTaskDrag
    let show: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        content.overlay {
            WeekDragHandle(drag: drag, show: show).accessibilityHidden(true)
        }
        #else
        let source = content.draggable(drag) {
            NevenActionIcon.schedule.image(26).foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 13))
        }
        if #available(macOS 26, *) {
            source.dragConfiguration(.init(operationsWithinApp: .init(allowCopy: false, allowMove: true),
                                           operationsOutsideApp: .init(allowCopy: false)))
        } else {
            source
        }
        #endif
    }
}

#if os(iOS)
// SwiftUI takes a snapshot of the entire row *before* switching to the drag
// preview. Supply the same glyph at lift and in flight so no text is duplicated.
private struct WeekDragHandle: UIViewRepresentable {
    let drag: WeekTaskDrag
    let show: () -> Void

    func makeUIView(context: Context) -> Handle {
        let view = Handle()
        view.isAccessibilityElement = false
        let interaction = UIDragInteraction(delegate: view)
        interaction.isEnabled = true
        view.addInteraction(interaction)
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(Handle.tapped)))
        return view
    }

    func updateUIView(_ view: Handle, context: Context) {
        view.item = drag
        view.show = show
    }

    final class Handle: UIView, UIDragInteractionDelegate {
        var item: WeekTaskDrag?
        var show: (() -> Void)?

        @objc func tapped() { show?() }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            guard let item, let data = try? JSONEncoder().encode(item) else { return [] }
            let provider = NSItemProvider()
            provider.registerDataRepresentation(for: WeekTaskDrag.type, visibility: .ownProcess) { completion in
                completion(data, nil)
                return nil
            }
            let value = UIDragItem(itemProvider: provider)
            value.previewProvider = { Self.preview() }
            return [value]
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            let preview = Self.preview()
            let target = UIDragPreviewTarget(container: self, center: session.location(in: self))
            return UITargetedDragPreview(view: preview.view, parameters: preview.parameters, target: target)
        }

        private static func preview() -> UIDragPreview {
            let icon = UIImageView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
            icon.image = NevenActionIcon.schedule.template(26)
            icon.contentMode = .center
            icon.tintColor = .white
            icon.backgroundColor = UIColor(PhonePalette.accent)
            icon.layer.cornerRadius = 13
            let params = UIDragPreviewParameters()
            params.visiblePath = UIBezierPath(roundedRect: icon.bounds, cornerRadius: 13)
            return UIDragPreview(view: icon, parameters: params)
        }
    }
}
#endif

// Always propose a move. The default copy badge is misleading for a reschedule.
private struct WeekMoveDestination: DropDelegate {
    @Binding var targeted: Bool
    let accept: (WeekTaskDrag) -> Bool

    func dropEntered(info: DropInfo) {
        #if os(iOS)
        if !targeted { UISelectionFeedbackGenerator().selectionChanged() }
        #endif
        targeted = true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let providers = info.itemProviders(for: [WeekTaskDrag.type])
        guard providers.count == 1, let provider = providers.first else { return false }
        _ = provider.loadTransferable(type: WeekTaskDrag.self) { result in
            guard case let .success(task) = result else { return }
            DispatchQueue.main.async { _ = accept(task) }
        }
        return true
    }
}
