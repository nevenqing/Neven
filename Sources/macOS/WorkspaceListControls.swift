import SwiftUI

extension Capture {
    var workspaceDeadlineStyle: (color: Color, weight: Font.Weight) {
        guard !completed, archivedTaskStatus == nil, let dueDate else {
            return (SuishouTheme.workspaceSecondaryText, .medium)
        }
        switch Calendar.current.compare(dueDate, to: .now, toGranularity: .day) {
        case .orderedAscending: return (SuishouTheme.workspaceOverdue, .semibold)
        case .orderedSame: return (SuishouTheme.workspaceToday, .semibold)
        case .orderedDescending: return (SuishouTheme.workspaceFutureDate, .medium)
        }
    }

    var workspaceListSymbol: String? {
        guard category == .collection else { return nil }
        switch attachment {
        case .image: return "photo"
        case .files(let urls):
            guard let file = urls.first else { return "doc" }
            switch AttachmentFileKind(file) {
            case .audio: return "waveform"
            case .video: return "film"
            case .image: return "photo"
            case .document: return "doc.text"
            }
        case nil: return link == nil ? nil : "globe"
        }
    }
}

struct WorkspaceSearchButton: View {
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            NevenActionIcon.search.control()
                .foregroundStyle(active ? SuishouTheme.workspaceUpcoming : SuishouTheme.workspaceSecondaryText)
                .background(active ? SuishouTheme.accentWash : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspaceControlStyle())
        .keyboardShortcut("f", modifiers: .command)
        .accessibilityLabel(label)
        .help(label + "（⌘F）")
    }
}

struct WorkspaceDeadlineButton: View {
    let record: Capture
    let hovered: Bool
    let apply: (TaskSchedule) -> Void
    @State private var showingDate = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dayStyle = Date.FormatStyle.dateTime.year().month().day().weekday(.wide)
        .locale(Locale(identifier: "zh_Hans_CN"))

    var body: some View {
        let suffix = record.deadlineSuffix
        let exact = record.dueDate.map { $0.formatted(Self.dayStyle) + suffix } ?? "设置日期"
        Button {
            showingDate = true
        } label: {
            HStack(spacing: 5) {
                if let date = record.dueDate {
                    let style = record.workspaceDeadlineStyle
                    if record.taskRecurrence != nil {
                        NevenActionIcon.recurrence.image(14).foregroundStyle(SuishouTheme.muted)
                    }
                    Text(record.completed ? Capture.deadlineLabel(for: date) : Capture.relativeDeadlineLabel(for: date) + suffix)
                        .font(.system(size: record.completed ? 11 : 11.5, weight: style.weight))
                        .monospacedDigit()
                        .foregroundStyle(style.color)
                } else {
                    NevenActionIcon.calendar.image(16)
                        .foregroundStyle(SuishouTheme.muted)
                        .frame(width: 18)
                        .opacity(hovered || showingDate || focused ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                }
            }
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 3)
            .padding(.leading, record.dueDate == nil ? 0 : 3)
            .frame(minHeight: 26)
        }
        .buttonStyle(WorkspaceControlStyle())
        .focused($focused)
        .disabled(record.completed)
        .help(exact)
        .accessibilityLabel(exact)
        .accessibilityValue(record.taskRecurrence?.label ?? "")
        .accessibilityIdentifier("taskRowDeadline")
        .popover(isPresented: $showingDate) {
            TaskDatePicker(schedule: TaskSchedule(record), recurrenceAnchor: record.taskRecurrenceAnchor) { selection in
                showingDate = false
                apply(selection)
            }
        }
    }
}

struct WorkspaceEmptyMessage: View {
    let symbol: String
    let title: String
    var module: NevenModule? = nil

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let module { module.glyph(32) }
                else { NevenActionIcon.named(symbol, size: 32).font(.system(size: 27, weight: .medium)) }
            }
                .foregroundStyle(SuishouTheme.muted.opacity(0.65))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
