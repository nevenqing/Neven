import SwiftUI

struct VoiceAIModeButton: View {
    @Binding var enabled: Bool

    var body: some View {
        Button { enabled.toggle() } label: {
            Label { Text("AI 模式") } icon: { AIEyeGlyph(size: 18) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(enabled ? PhonePalette.accent : PhonePalette.secondaryText)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(enabled ? PhonePalette.selection : PhonePalette.line.opacity(0.45), in: Capsule())
                .frame(minHeight: 44)
        }
        .accessibilityValue(enabled ? "开启" : "关闭")
        .accessibilityIdentifier("voiceTaskAI")
    }
}

struct VoiceTaskReview: View {
    let store: CaptureStore
    let draft: PhoneVoiceDraft
    @State var plan: VoiceTaskPlan
    @ObservedObject var sync: CaptureFolderSync
    let saved: (Capture, Int) -> Void
    var recordAgain: (() -> Void)? = nil
    @State private var persisted: VoiceTaskPlan?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(VoiceTaskModel.modeKey) private var preferAI = true
    @AppStorage(VoiceTaskModel.consentKey) private var permission = ""
    @State private var approval: CaptureModelConfig?
    @State private var settings = false
    @State private var confirmDiscard = false
    @State private var finished = false
    @State private var status: String?
    @State private var error: String?
    @State private var request: UUID?
    @State private var busy = false
    @State private var original = false

    private var input: VoiceTaskInput {
        .init(plan.raw, draft: draft, catalog: sync.browseCatalog)
    }

    private var service: CaptureModelConfig? { VoiceTaskModel.available }
    private var cloud: Bool { !permission.isEmpty && permission == service?.approvalID?.uuidString }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { keep() } label: {
                    NevenActionIcon.close.control().foregroundStyle(PhonePalette.icon)
                }.accessibilityLabel("关闭并保留草稿")
                Text("语音任务").font(.headline)
                Spacer()
                VoiceAIModeButton(enabled: Binding(get: { plan.ai }, set: setMode))
            }
            .padding(.horizontal, 12).padding(.top, 13)
            if plan.ai {
                if !plan.split.isEmpty {
                    Picker("整理方式", selection: page) {
                        Text(plan.split.count == 1 ? "保留 1 项" : "拆成 \(plan.split.count) 项").tag(true)
                        Text("合为一项").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 18).padding(.top, 10)
                    TabView(selection: page) {
                        tasks(true).tag(true)
                        tasks(false).tag(false)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else if plan.single != nil {
                    tasks(false)
                } else {
                    Spacer()
                    ProgressView("正在整理任务…")
                    Spacer()
                }
            } else {
                ScrollView {
                    TextField("说下你要做的事", text: raw, axis: .vertical)
                        .font(.body).lineSpacing(5).lineLimit(5...)
                        .accessibilityIdentifier("voiceRawText")
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                }
                .scrollDismissesKeyboard(.interactively).padding(16)
            }
            footer
        }
        .background(PhonePalette.canvas.ignoresSafeArea())
        .tint(PhonePalette.accent)
        .interactiveDismissDisabled(persisted != plan)
        .task { if plan.ai && plan.single == nil { request = UUID() } }
        .task(id: busy ? request : nil) {
            guard busy, let id = request else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard request == id, busy else { return }
            request = nil
            busy = false
            status = "云端响应较慢，已保留本机结果"
        }
        .task(id: request) { if let id = request { await analyze(id) } }
        .task(id: plan) {
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            persist()
        }
        .onChange(of: scene) { _, phase in
            if phase != .active { persist() }
        }
        .onDisappear { persist() }
        .alert("用 \(approval?.provider.name ?? "AI 服务") 整理语音任务？",
               isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }),
               presenting: approval) { config in
            Button("仅本机", role: .cancel) {}
            Button("开启") {
                guard service == config, let id = config.approvalID else { return }
                UserDefaults.standard.set(CaptureModelPreferences.classify ? id.uuidString : "", forKey: VoiceTaskModel.topicsKey)
                permission = id.uuidString
                request = UUID()
            }
        } message: { config in
            Text("开启后，AI 模式会向 \(config.provider.name) 发送本条转写文字（最多 3000 字）\(CaptureModelPreferences.classify ? "和任务分类名" : "")，不会发送录音。你可以随时切回本机。")
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                CaptureModelSettingsView().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } }
                }
            }
        }
        .confirmationDialog("放弃这段语音和未保存的任务？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("删除录音和草稿", role: .destructive) {
                do { try draft.discard(); finished = true; request = nil; dismiss() }
                catch { self.error = "删除失败，录音仍在本机" }
            }
        }
    }

    private var page: Binding<Bool> {
        Binding(get: { plan.useSplit }, set: { split in
            guard split != plan.useSplit else { return }
            edited()
            withAnimation(reduceMotion ? nil : .snappy) { plan.useSplit = split }
        })
    }

    private var raw: Binding<String> {
        Binding(get: { plan.raw }, set: {
            guard $0 != plan.raw else { return }
            edited()
            plan.raw = $0
            plan.single = nil
            plan.split = []
            plan.useSplit = false
            plan.provider = nil
        })
    }

    private func binding(_ row: VoiceTaskItem, split: Bool) -> Binding<VoiceTaskItem> {
        Binding(get: {
            (split ? plan.split.first(where: { $0.id == row.id }) : plan.single) ?? row
        }, set: { next in
            edited()
            if split, let index = plan.split.firstIndex(where: { $0.id == row.id }) {
                plan.split[index] = next
            } else if !split, plan.single?.id == row.id {
                plan.single = next
            }
        })
    }

    private func tasks(_ split: Bool) -> some View {
        let rows = split ? plan.split : plan.single.map { [$0] } ?? []
        let topics = input.topics
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { row in
                    VoiceTaskCard(item: binding(row, split: split), topics: topics,
                                  removable: split && rows.count > 1,
                                  included: !plan.omitted.contains(row.id), toggle: {
                        edited()
                        if !plan.omitted.insert(row.id).inserted { plan.omitted.remove(row.id) }
                    }, beginEditing: edited) {
                        guard split, plan.split.count > 1 else { return }
                        edited()
                        plan.omitted.remove(row.id)
                        withAnimation(reduceMotion ? nil : .snappy) { plan.split.removeAll { $0.id == row.id } }
                    }
                }
                DisclosureGroup(isExpanded: $original) {
                    Text(plan.transcript).font(.callout).foregroundStyle(PhonePalette.secondaryText)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                } label: {
                    NevenActionIcon.waveform.label("转写原文").font(.subheadline)
                }.padding(.horizontal, 6).padding(.top, 6)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error {
                Text(error).font(.footnote).foregroundStyle(PhonePalette.overdue)
            }
            if plan.ai, let status {
                HStack {
                    Text(status).foregroundStyle(PhonePalette.secondaryText)
                    Spacer()
                    if cloud && !plan.edited && VoiceTaskModel.supports(plan.raw) {
                        Button("重试") { request = UUID() }
                    }
                }.font(.footnote)
            }
            HStack(spacing: 10) {
                Menu {
                    if let recordAgain {
                        Button {
                            guard persist() else { return }
                            request = nil
                            finished = true
                            recordAgain()
                        } label: { NevenActionIcon.microphone.label("保留草稿并另录") }
                    }
                    Button(role: .destructive) { confirmDiscard = true } label: {
                        NevenActionIcon.trash.label("放弃这段录音")
                    }
                } label: { NevenActionIcon.more.control() }
                .foregroundStyle(PhonePalette.secondaryText).accessibilityLabel("录音选项")
                if plan.ai {
                    #if BRACKET_PUBLIC_CN
                    Text("本机整理").font(.subheadline).foregroundStyle(.secondary)
                    #else
                    Menu {
                        Button {
                            permission = ""
                            UserDefaults.standard.removeObject(forKey: VoiceTaskModel.topicsKey)
                            busy = false
                            status = nil
                            if !plan.edited { request = UUID() }
                            else { plan.provider = nil }
                        } label: {
                            (cloud ? NevenActionIcon.phone : .check).label("仅在本机整理")
                        }
                        if let service {
                            Button {
                                if !cloud { approval = service }
                                else if !plan.edited { request = UUID() }
                            } label: {
                                (cloud ? NevenActionIcon.check : .cloud).label("使用 " + service.provider.name)
                            }.disabled(plan.edited || busy)
                        }
                        NevenActionIcon.settings.button("智能助手设置") { settings = true }
                    } label: {
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.small) }
                            Text(busy ? "整理中" : (plan.provider ?? "本机整理")).lineLimit(1)
                            NevenActionIcon.down.image(14)
                        }
                        .font(.subheadline).frame(minHeight: 44)
                    }.accessibilityIdentifier("voiceTaskService")
                    #endif
                }
                Spacer(minLength: 0)
                if busy {
                    Button("用本机结果") {
                        request = nil
                        busy = false
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 46)
                } else {
                    saveButton
                }
            }
        }.padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var saveButton: some View {
        Button(action: submit) {
            Text(plan.ai && plan.useSplit ? "保存 \(plan.tasks.count) 项" : "保存")
                .font(.body.weight(.semibold)).padding(.horizontal, 20)
                .frame(minHeight: 46).foregroundStyle(.white)
                .background(PhonePalette.action, in: Capsule())
        }
        .disabled(!plan.ready || finished)
        .opacity(plan.ready ? 1 : 0.45)
        .accessibilityIdentifier("voiceTaskSave")
    }

    private func setMode(_ enabled: Bool) {
        guard !enabled || !plan.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "先输入任务内容"; return
        }
        request = nil
        busy = false
        error = nil
        status = nil
        preferAI = enabled
        plan.ai = enabled
        if enabled && plan.single == nil { request = UUID() }
    }

    private func edited() {
        request = nil
        plan.edited = true
        busy = false
        error = nil
        status = nil
    }

    private func analyze(_ id: UUID) async {
        let value = input
        let useCloud = cloud ? service : nil
        let (local, one) = await Task.detached {
            (VoiceTaskPlanner.local(value), VoiceTaskPlanner.single(value))
        }.value
        guard plan.ai, request == id, !Task.isCancelled, !finished else { return }
        plan.set(local, combined: one)
        status = nil
        guard let config = useCloud, scene == .active else { return }
        guard VoiceTaskModel.supports(value.text) else {
            status = "长文本或含链接，本次在本机整理"
            return
        }
        busy = true
        do {
            let items = try await VoiceTaskModel.remote(value, config: config)
            guard plan.ai, request == id, !Task.isCancelled, !finished else { return }
            plan.set(items, combined: one, provider: config.provider.name)
        } catch {
            guard request == id, !Task.isCancelled, !finished else { return }
            status = "云端未完成，已保留本机结果和原文"
        }
        busy = false
    }

    @discardableResult private func persist() -> Bool {
        guard !finished, plan != persisted else { return true }
        do { try plan.persist(draft); persisted = plan; return true }
        catch { self.error = "草稿没有写入，请先保存任务"; return false }
    }

    private func keep() {
        guard persist() else { return }
        request = nil
        dismiss()
    }

    private func submit() {
        guard plan.ready, !busy, !finished else { return }
        request = nil
        busy = false
        do {
            let records = try plan.commit(draft, store: store, catalog: sync.browseCatalog)
            finished = true
            dismiss()
            if let first = records.first { saved(first, records.count) }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "保存失败，录音和草稿已保留"
        }
    }
}

private struct VoiceTaskCard: View {
    @Binding var item: VoiceTaskItem
    let topics: [VoiceTaskTopic]
    let removable: Bool
    let included: Bool
    let toggle: () -> Void
    let beginEditing: () -> Void
    let remove: () -> Void

    @State private var scheduling = false
    @State private var tagging = false
    @State private var tagText = ""
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var size

    private var schedule: TaskSchedule {
        TaskSchedule(date: item.date, precision: item.precision, recurrence: item.recurrence)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if removable || !included {
                    Button(action: toggle) {
                        (included ? NevenActionIcon.checked : .empty).image(24)
                            .foregroundStyle(included ? PhonePalette.accent : PhonePalette.tertiaryText)
                            .padding(10).contentShape(Rectangle()).padding(-10)
                    }
                    .accessibilityLabel(included ? "暂不保存这项" : "选中这项")
                    .accessibilityIdentifier("voiceTaskInclude")
                }
                TextField("任务名称", text: $item.title, axis: .vertical)
                    .font(.body.weight(.medium)).lineLimit(1...6).focused($editing)
                    .accessibilityIdentifier("voiceTaskTitle")
            }
            if item.source.count > 36 && item.source != item.title {
                Text(item.source).font(.footnote).lineLimit(2).foregroundStyle(PhonePalette.secondaryText)
            }
            if !item.tags.isEmpty {
                Button(action: editTags) { Text(item.tags.map { "#" + $0 }.joined(separator: "  ")).lineLimit(2) }
                    .font(.footnote).foregroundStyle(RecordTimeColor.metadata)
            }
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                                                : AnyLayout(HStackLayout(spacing: 4))
            layout {
                Button { beginEditing(); scheduling = true } label: {
                    Label {
                        Text(schedule.label ?? "日期")
                    } icon: {
                        if item.recurrence == nil {
                            NevenActionIcon.calendar.image(17)
                        } else {
                            NevenActionIcon.recurrence.image(17).foregroundStyle(RecordTimeColor.metadata)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(RecordTimeColor.deadline(item.date))
                    .frame(minHeight: 40)
                }.accessibilityIdentifier("voiceTaskDate").layoutPriority(1)
                Menu {
                    ForEach([3, 2, 1, 0], id: \.self) { level in
                        Button { item.priority = level } label: {
                            (level == item.priority ? NevenActionIcon.check : .flag)
                                .label(["无优先级", "低优先级", "中优先级", "高优先级"][level])
                        }
                    }
                } label: {
                    (item.priority == 0 ? NevenActionIcon.flag : .priority).image(19)
                        .foregroundStyle(item.priority == 3 ? Color.red : item.priority == 2 ? .orange :
                                         item.priority == 1 ? PhonePalette.accent : PhonePalette.secondaryText)
                        .frame(width: 40, height: 40)
                }.accessibilityLabel("优先级").accessibilityIdentifier("voiceTaskPriority")
                if !size.isAccessibilitySize { Spacer(minLength: 0) }
                Menu {
                    topicOption(nil, name: "待分类")
                    ForEach(topics) { topic in topicOption(topic.id, name: topic.name) }
                } label: {
                    (item.topicID == nil ? NevenActionIcon.tray : .folder)
                        .label(item.topicID == nil ? "待分类" : topics.first { $0.id == item.topicID }?.name ?? "重选分类", size: 17)
                        .lineLimit(1).frame(minHeight: 40)
                }
                .foregroundStyle(RecordTimeColor.metadata)
                .accessibilityIdentifier("voiceTaskTopic")
                Menu { actions } label: {
                    NevenActionIcon.more.image(19).frame(width: 38, height: 40).contentShape(Rectangle())
                }.accessibilityLabel("更多操作").accessibilityIdentifier("voiceTaskMore")
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .opacity(included ? 1 : 0.63)
        .contentShape(Rectangle()).contextMenu { actions }
        .onChange(of: editing) { _, active in if active { beginEditing() } }
        .alert("标签", isPresented: $tagging) {
            TextField("用空格或逗号分隔", text: $tagText)
            Button("取消", role: .cancel) {}
            Button("完成") {
                item.tags = VoiceTaskItem.tags(from: tagText)
            }
        }
        .sheet(isPresented: $scheduling) {
            PhoneScheduleSheet(initial: schedule) { next, _ in
                item.date = next.date
                item.precision = next.precision
                item.recurrence = next.recurrence
                return true
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button(action: editTags) { NevenActionIcon.tag.label("编辑标签") }
        if removable {
            Button(role: .destructive, action: remove) { NevenActionIcon.trash.label("移除这项") }
        }
    }

    private func editTags() {
        beginEditing()
        tagText = item.tags.joined(separator: " ")
        tagging = true
    }

    private func topicOption(_ id: String?, name: String) -> some View {
        Button { item.topicID = id } label: {
            (id == item.topicID ? NevenActionIcon.check : id == nil ? .tray : .folder).label(name)
        }
    }
}
