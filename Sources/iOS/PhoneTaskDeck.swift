import SwiftUI
import UIKit

// Session-only navigation. No copies of task text, and a left swipe never
// writes a reminder, changes a date or syncs a "skipped" flag to other devices.
@MainActor
final class PhoneReviewRound: ObservableObject {
    struct Step {
        let id: UUID
        let completion: CaptureStore.CompletionAction?
    }
    private(set) var scope = ""
    private(set) var hidden = Set<UUID>()
    private(set) var restored: UUID?
    private(set) var done = 0
    @Published private(set) var steps: [Step] = []

    func reset(_ key: String) {
        scope = key
        hidden.removeAll()
        restored = nil
        done = 0
        steps.removeAll()
    }

    func advance(_ task: Capture, completing: Bool, store: CaptureStore) -> Bool {
        guard !hidden.contains(task.id) else { return false }
        var token: CaptureStore.CompletionAction?
        if completing {
            guard let action = store.completeForReview(task.id, revision: task.updatedAt) else { return false }
            token = action
            // A recurring task's next occurrence belongs to the next round.
            if let next = action.notice.successorID { hidden.insert(next) }
            done += 1
        } else {
            guard store.records.contains(where: {
                $0.id == task.id && $0.updatedAt == task.updatedAt && !$0.completed && $0.kind == .task
            }) else { return false }
        }
        restored = nil
        hidden.insert(task.id)
        steps.append(Step(id: task.id, completion: token))
        return true
    }

    func undo(store: CaptureStore) -> Bool {
        guard let step = steps.last else { return false }
        var success = true
        if let action = step.completion {
            success = store.undoReviewedCompletion(action)
            if let next = action.notice.successorID { hidden.remove(next) }
            done -= 1
        } else {
            success = store.records.contains { $0.id == step.id && $0.kind == .task && !$0.completed }
        }
        hidden.remove(step.id)
        restored = success ? step.id : nil
        steps.removeLast()
        return success
    }
}

struct PhoneTaskDeck: View {
    let store: CaptureStore
    @ObservedObject var round: PhoneReviewRound
    let scope: String
    let records: [Capture]
    let now: Date
    let calendar: Calendar
    let topic: (Capture) -> String?
    let open: (UUID) -> Void
    let schedule: (UUID) -> Void
    let list: () -> Void
    @State private var notice: String?
    @State private var returningFrom: CGFloat = 0
    @State private var exiting = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let pending = records.filter { !$0.completed && $0.archivedTaskStatus == nil && !round.hidden.contains($0.id) }
        let front = round.restored.flatMap { id in pending.first { $0.id == id } } ?? pending.first
        VStack(spacing: 0) {
            if let task = front {
                let next = pending.first { $0.id != task.id }
                HStack(spacing: 14) {
                    Text("本轮剩余 \(pending.count) 项").font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(PhonePalette.secondaryText).layoutPriority(1)
                        .accessibilityIdentifier("reviewCount")
                    ProgressView(value: Double(round.steps.count), total: Double(pending.count + round.steps.count))
                        .tint(PhonePalette.accent).accessibilityHidden(true)
                }
                .padding(.horizontal, 6).padding(.vertical, 12)
                ReviewStack(task: task, next: next, hasThird: pending.count > 2,
                            now: now, calendar: calendar, topic: topic, open: open, schedule: schedule,
                            returningFrom: returningFrom, exiting: $exiting) { complete in
                    guard round.scope == scope else { return }
                    returningFrom = 0
                    if round.advance(task, completing: complete, store: store) {
                        notice = nil
                        PhoneFeedback.confirm()
                    } else {
                        notice = "任务有变化，未处理。请重试"
                    }
                }
                .id(task.id)
                .padding(.bottom, 20)
            } else {
                summary
            }
            HStack(spacing: 12) {
                if let notice {
                    Text(notice)
                } else if let step = round.steps.last {
                    (step.completion == nil ? NevenActionIcon.clock : .done)
                        .label(step.completion == nil ? "已放到下一轮" : "已完成")
                } else if front != nil {
                    Text("左滑先放一放，右滑完成")
                }
                if !round.steps.isEmpty {
                    Button(action: undo) {
                        NevenActionIcon.undo.label("撤销").fontWeight(.semibold)
                            .frame(minWidth: 56, minHeight: 44).contentShape(Rectangle())
                    }
                    .foregroundStyle(PhonePalette.accent)
                    .accessibilityIdentifier("reviewUndo")
                    .disabled(exiting)
                }
            }
            .font(.subheadline).foregroundStyle(PhonePalette.secondaryText)
            .frame(minHeight: 50)
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 19)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhonePalette.canvas)
        .onAppear { if round.scope != scope { round.reset(scope) } }
    }

    private var summary: some View {
        VStack(spacing: 16) {
            NevenActionIcon.done.image(40).foregroundStyle(PhonePalette.reviewDone)
            Text(round.steps.isEmpty ? "当前没有待办" : "这一轮看完了").foregroundStyle(PhonePalette.ink)
                .font(.title2.bold()).accessibilityIdentifier("reviewSummary")
            if !round.steps.isEmpty {
                Text("完成 \(round.done) 项，放一放 \(round.steps.count - round.done) 项")
                    .foregroundStyle(PhonePalette.secondaryText)
            }
            if !records.isEmpty {
                Button("再看一轮") {
                    notice = nil
                    returningFrom = 0
                    round.reset(scope)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("reviewAgain")
            }
            Button("查看任务列表", action: list).frame(minHeight: 44).accessibilityIdentifier("reviewList")
        }
        .tint(PhonePalette.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func undo() {
        guard !exiting, let last = round.steps.last else { return }
        returningFrom = reduced ? 0 : (last.completion == nil ? -1 : 1)
        let success = round.undo(store: store)
        notice = success ? nil : "任务已变更，无法撤销"
        if success { PhoneFeedback.confirm() }
    }
}

// Only this small stack observes per-frame gesture updates. CaptureStore and
// the list projection are untouched until a confirmed exit has finished.
private struct ReviewStack: View {
    let task: Capture
    let next: Capture?
    let hasThird: Bool
    let now: Date
    let calendar: Calendar
    let topic: (Capture) -> String?
    let open: (UUID) -> Void
    let schedule: (UUID) -> Void
    let returningFrom: CGFloat
    @Binding var exiting: Bool
    let commit: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var tracking = false
    @State private var offset: CGFloat = 0
    @State private var anchor: Date?
    @State private var leaving = false
    @State private var armed = false
    @State private var arrived = false
    @State private var vertical: CGFloat = 0
    @State private var direction: CGFloat = 1
    private let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let amount = TaskReviewSwipe.progress(offset, width: width)
            let translation = arrived || reduced ? offset : returningFrom * width * 1.10
            let lift = reduced ? 0 : amount
            let compact = proxy.size.height < 360
            ZStack {
                if hasThird {
                    shape.fill(PhonePalette.surface)
                        .shadow(color: .black.opacity(0.075), radius: 5, y: 3)
                        .scaleEffect(0.86 + 0.07 * lift, anchor: .bottom).offset(y: 18 - lift * 9)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if let next {
                    sheet(next, compact: compact, width: width)
                        .accessibilityRepresentation { EmptyView() }
                        .scaleEffect(0.93 + 0.07 * lift, anchor: .bottom)
                        .offset(y: 9 - 9 * lift)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                sheet(task, compact: compact, width: width)
                    .contentShape(shape)
                    .highPriorityGesture(drag(width: width))
                    .overlay { veil(amount).accessibilityRepresentation { EmptyView() } }
                    .rotationEffect(.degrees(reduced ? 0 : max(-8, min(8, translation / width * 16))),
                                    anchor: UnitPoint(x: 0.5, y: 0.88))
                    .offset(x: reduced ? 0 : translation, y: reduced ? 0 : vertical)
                    .opacity(reduced && leaving ? 0 : 1)
                    .allowsHitTesting(!leaving)
            }
            .onAppear {
                if returningFrom != 0 && !reduced {
                    withAnimation(.spring(duration: 0.34, bounce: 0.13)) { arrived = true }
                } else {
                    arrived = true
                }
            }
            .onChange(of: tracking) { _, active in
                if !active && !leaving && anchor != nil { settle() }
            }
            .onChange(of: task.updatedAt) { _, _ in
                if !leaving { settle() }
            }
            .onDisappear {
                if leaving { leaving = false; exiting = false }
            }
        }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 7, coordinateSpace: .global)
            .updating($tracking) { _, state, _ in state = true }
            .onChanged { event in
                guard !leaving else { return }
                let dx = event.translation.width
                if anchor == nil {
                    guard abs(dx) > abs(event.translation.height) * 1.25 else { return }
                    anchor = task.updatedAt
                }
                if abs(dx) > 1 { direction = dx > 0 ? 1 : -1 }
                offset = dx
                vertical = max(-16, min(16, event.translation.height * 0.14))
                let crossed = abs(dx) >= width * (armed ? 0.24 : 0.27)
                if crossed && !armed { UISelectionFeedbackGenerator().selectionChanged() }
                armed = crossed
            }
            .onEnded { event in
                guard !leaving, anchor != nil else { return }
                let dx = event.translation.width
                let vx = event.velocity.width
                switch TaskReviewSwipe.release(dx, speed: vx, width: width) {
                case .cancel: settle()
                case .complete: send(true, width: width, speed: abs(vx))
                case .skip: send(false, width: width, speed: abs(vx))
                }
            }
    }

    private func settle() {
        anchor = nil
        armed = false
        withAnimation(reduced ? .easeOut(duration: 0.1) : .spring(duration: 0.32, bounce: 0.15)) {
            offset = 0
            vertical = 0
        }
    }

    private func send(_ complete: Bool, width: CGFloat, speed: CGFloat = 0) {
        guard !leaving, anchor == nil || anchor == task.updatedAt else { return }
        exiting = true
        direction = complete ? 1 : -1
        let duration = reduced ? 0.1 : anchor == nil ? 0.26 : max(0.105, 0.19 - speed / 20000)
        withAnimation(.easeIn(duration: duration)) {
            leaving = true
            offset = (complete ? 1 : -1) * max(width * 1.45, abs(offset))
        } completion: {
            guard leaving else { return }
            leaving = false
            exiting = false
            commit(complete)
            settle()
        }
    }

    private func veil(_ amount: CGFloat) -> some View {
        let complete = direction > 0
        let color = complete ? Color(red: 0.04, green: 0.50, blue: 0.37) : Color(red: 0.95, green: 0.71, blue: 0.29)
        let foreground: Color = complete ? .white : Color(red: 0.19, green: 0.14, blue: 0.07)
        return ZStack {
            shape.fill(color.opacity(0.95))
            VStack(spacing: 9) {
                (complete ? NevenActionIcon.check : .clock).image(32)
                    .foregroundStyle(color)
                    .frame(width: 60, height: 60).background(foreground, in: Circle())
                Text(complete ? "已完成" : "先放一放").font(.title.bold())
                Text(amount >= 1 ? (complete ? "松手完成任务" : "松手跳过本轮") : "松手回到原位")
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(foreground).scaleEffect(reduced ? 1 : 0.85 + 0.15 * amount)
        }
        .opacity(max(0, (amount - 0.12) / 0.88))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func sheet(_ record: Capture, compact: Bool, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 14) {
            HStack(spacing: 8) {
                Button { schedule(record.id) } label: {
                    HStack(spacing: 5) {
                        NevenActionIcon.clock.image(17)
                        Text(record.dueDate.map {
                            Capture.relativeDeadlineLabel(for: $0, today: now, calendar: calendar) + record.deadlineSuffix
                        } ?? "设置日期")
                        if record.taskRecurrence != nil { NevenActionIcon.recurrence.image(15) }
                    }
                    .fontWeight(.medium)
                    .foregroundStyle(record.deadlineColor(now: now, calendar: calendar))
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .layoutPriority(1)
                .accessibilityLabel(record.dueDate.map { Capture.exactDeadlineLabel(for: $0, calendar: calendar)
                    + record.deadlineSuffix + (record.taskRecurrence == nil ? "" : "，重复") } ?? "设置日期")
                .accessibilityIdentifier(record.id == task.id ? "reviewDate" : "")
                Spacer(minLength: 0)
                NevenActionIcon.folder.label(topic(record) ?? "待分类")
                    .foregroundStyle(PhonePalette.secondaryText)
            }
            .font(.subheadline).lineLimit(1)
            ReviewBody(record: record, compact: compact) { open(record.id) }
                .accessibilityIdentifier(record.id == task.id ? "reviewDetail" : "")
            HStack(spacing: 10) {
                action(false, width: width, compact: compact)
                    .accessibilityIdentifier(record.id == task.id ? "reviewLater" : "")
                action(true, width: width, compact: compact)
                    .accessibilityIdentifier(record.id == task.id ? "reviewDone" : "")
            }
        }
        .buttonStyle(ReviewTapStyle())
        .padding(.horizontal, compact ? 15 : 20)
        .padding(.top, compact ? 6 : 12).padding(.bottom, compact ? 10 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhonePalette.surface, in: shape).clipShape(shape)
        .overlay { shape.strokeBorder(PhonePalette.line.opacity(0.52), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.065), radius: 7, y: 3)
    }

    private func action(_ complete: Bool, width: CGFloat, compact: Bool) -> some View {
        let color = complete ? PhonePalette.reviewDone : PhonePalette.reviewLater
        return Button { send(complete, width: width) } label: {
            HStack(spacing: 5) {
                if !complete { NevenActionIcon.back.image(15) }
                Text(complete ? "已完成" : "先放一放").font(.subheadline.weight(.semibold))
                if complete { NevenActionIcon.forward.image(15) }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 52)
            .lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(color)
            .background(color.opacity(0.095), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .accessibilityLabel(complete ? "标为完成" : "先放一放")
    }
}

// A standard Button can still fire when the finger ends inside the moving
// card. Recognize a stationary tap independently of drag distance and rebound.
private struct ReviewTapStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .onTapGesture { configuration.trigger() }
            .accessibilityAction { configuration.trigger() }
    }
}

private struct ReviewBody: View {
    let record: Capture
    let compact: Bool
    let open: () -> Void

    var body: some View {
        let text = record.phoneListText
        return Button(action: open) {
            VStack(alignment: .leading, spacing: compact ? 6 : 14) {
                Text(text.title).font(.title2.bold()).foregroundStyle(PhonePalette.ink)
                    .lineSpacing(4).lineLimit(compact ? 2 : 4).layoutPriority(2)
                if let summary = text.summary {
                    Text(summary).font(.body).lineSpacing(4).lineLimit(compact ? 1 : 3)
                        .foregroundStyle(PhonePalette.secondaryText)
                }
                if !compact, let source = context {
                    VStack(alignment: .leading, spacing: 7) {
                        source.icon.label(source.label).font(.footnote)
                            .foregroundStyle(PhonePalette.secondaryText)
                        Text(source.body).font(.subheadline).lineSpacing(3).lineLimit(3)
                            .foregroundStyle(PhonePalette.ink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(PhonePalette.canvas, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel([text.title, text.summary].compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("打开任务详情")
    }

    private var context: (icon: NevenActionIcon, label: String, body: String)? {
        if let voice = record.originalTranscript, !voice.isEmpty {
            return record.origin == .watchVoice ? (.watch, "Apple Watch 语音", voice) : (.waveform, "语音原文", voice)
        }
        if let file = record.attachment { return (.attachment, "附件", file.title) }
        if let raw = record.originalTaskInput, !raw.isEmpty, raw != record.phoneListText.title {
            return (.document, "原始记录", raw)
        }
        return nil
    }
}
