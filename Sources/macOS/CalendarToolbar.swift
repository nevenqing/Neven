import SwiftUI

struct TaskCalendarToolbar<CategoryPicker: View>: View {
    let categoryTitle: String
    let categorySelection: String?
    @Binding var categoriesOpen: Bool
    @Binding var selectedDay: Date
    @Binding var period: TaskCalendarPeriod
    let undated: [Capture]
    var overdue: [Capture] = []
    let onCreate: () -> Void
    let onOpen: (Capture) -> Void
    let onList: () -> Void
    let onSearch: () -> Void
    @ViewBuilder let categoryPicker: () -> CategoryPicker

    @State private var showingUndated = false
    @State private var showingOverdue = false
    @State private var showingPeriods = false

    var body: some View {
        CalendarToolbarLayout {
            heading
            controls
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .foregroundStyle(SuishouTheme.ink)
        .onChange(of: categorySelection) { categoriesOpen = false }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            Text(period.title(containing: selectedDay))
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Text("·").foregroundStyle(SuishouTheme.muted).accessibilityHidden(true)
            Button { categoriesOpen.toggle() } label: {
                HStack(spacing: 4) {
                    Text(categoryTitle).font(.system(size: 13)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                }
                .frame(maxWidth: 124, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceControlStyle())
            .foregroundStyle(SuishouTheme.muted)
            .keyboardShortcut("s", modifiers: [.command, .control])
            .help("切换任务分类（⌃⌘S）")
            .accessibilityLabel("切换任务分类")
            .accessibilityValue(categoryTitle)
            .popover(isPresented: $categoriesOpen, arrowEdge: .bottom, content: categoryPicker)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button(action: onCreate) {
                Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceControlStyle())
            .calendarControlOutline()
            .accessibilityLabel("在所选日期新建任务")
            .help("在所选日期新建任务")

            Button { showingPeriods.toggle() } label: {
                HStack(spacing: 5) {
                    Text(period == .month ? "月" : "周")
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }
                .frame(width: 46, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceControlStyle())
            .calendarControlOutline()
            .accessibilityLabel("日历视图")
            .accessibilityValue(period.rawValue)
            .accessibilityIdentifier("taskCalendarPeriod")
            .help("切换月视图或周视图")
            .popover(isPresented: $showingPeriods, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(TaskCalendarPeriod.allCases, id: \.self) { option in
                        Button {
                            period = option
                            showingPeriods = false
                        } label: {
                            HStack(spacing: 8) {
                                Text(option.rawValue)
                                Spacer()
                                if period == option {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .medium))
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(width: 96, height: 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceControlStyle())
                        .accessibilityAddTraits(period == option ? .isSelected : [])
                    }
                }
                .font(.system(size: 13))
                .padding(5)
            }

            HStack(spacing: 0) {
                stepButton(-1)
                Divider().frame(height: 20)
                Button { selectedDay = Date() } label: {
                    Text("今天").padding(.horizontal, 6)
                        .frame(height: 28).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceControlStyle())
                .help("回到今天")
                Divider().frame(height: 20)
                stepButton(1)
            }
            .calendarControlOutline()

            if !overdue.isEmpty {
                taskListButton("逾期", icon: "clock.badge.exclamationmark", tasks: overdue,
                               color: SuishouTheme.overdue, isPresented: $showingOverdue)
            }
            if !undated.isEmpty {
                taskListButton("未安排日期", icon: "tray", tasks: undated,
                               color: SuishouTheme.muted, isPresented: $showingUndated)
            }
            Button(action: onList) {
                Image(systemName: "list.bullet").font(.system(size: 14)).frame(width: 28, height: 28)
            }
            .buttonStyle(WorkspaceControlStyle())
            .accessibilityLabel("返回任务列表").help("返回任务列表")
            WorkspaceSearchButton(label: "搜索任务", action: onSearch)
        }
        .font(.system(size: 13, weight: .medium))
        .fixedSize()
    }

    private func stepButton(_ direction: Int) -> some View {
        let label = period == .week
            ? (direction < 0 ? "上一周" : "下一周")
            : (direction < 0 ? "上个月" : "下个月")
        return Button { selectedDay = period.step(direction, from: selectedDay) } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle())
        .accessibilityLabel(label).help(label)
    }

    private func taskListButton(_ title: String, icon: String, tasks: [Capture],
                                color: Color, isPresented: Binding<Bool>) -> some View {
        Button { isPresented.wrappedValue.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(tasks.count.formatted()).monospacedDigit()
            }
            .padding(.horizontal, 6)
            .frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle())
        .foregroundStyle(color)
        .accessibilityLabel(title).accessibilityValue("\(tasks.count) 项任务")
        .help(title + "（\(tasks.count)）")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .accessibilityAddTraits(.isHeader)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tasks) { task in
                            Button {
                                isPresented.wrappedValue = false
                                onOpen(task)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: task.completed ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(SuishouTheme.muted)
                                    Text(task.taskDisplayTitle)
                                        .lineLimit(1).strikethrough(task.completed)
                                }
                                .font(.system(size: 13))
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WorkspaceControlStyle())
                        }
                    }
                }
                .frame(height: CGFloat(min(tasks.count, 8)) * 32)
            }
            .frame(width: 260, alignment: .leading)
        }
    }
}

private extension View {
    func calendarControlOutline() -> some View {
        background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 7))
    }
}

// Keep the same popover anchors when the controls wrap to a second line.
private struct CalendarToolbarLayout: Layout {
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let title = subviews[0].sizeThatFits(.unspecified)
        let controls = subviews[1].sizeThatFits(.unspecified)
        let fitWidth = title.width + gap + controls.width
        let proposedWidth = proposal.width ?? fitWidth
        let width = proposedWidth.isFinite ? proposedWidth : fitWidth
        let height = width >= fitWidth ? max(title.height, controls.height) : title.height + 6 + controls.height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let title = subviews[0].sizeThatFits(.unspecified)
        let controls = subviews[1].sizeThatFits(.unspecified)
        if title.width + gap + controls.width <= bounds.width {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .init(title))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .init(controls))
        } else {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: title.height))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: .init(controls))
        }
    }
}
