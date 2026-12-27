import SwiftUI

/// Only loads text in response to an explicit preview. No sample reaches the document store.
@MainActor
struct JournalFirstLook: View {
    let savedDay: String?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var documents = JournalDocumentStore.shared
    @State private var preview: [JournalItem]?
    @State private var label = ""
    @State private var error: String?
    @State private var example = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                NevenModule.diary.glyph(21).foregroundStyle(.tint)
                Text(savedDay ?? "本机记录预览").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let day = savedDay, let page = documents.days[day] {
                let entries = JournalItem.chronological(page.timelineItems)
                Text("正文 \(entries.count) 条 · 其他记录 \(page.otherRecords?.count ?? 0) 条 · 待确认 \(page.pending.count) 条")
                    .foregroundStyle(.secondary)
                if entries.isEmpty {
                    Text("当天暂无正文。可以在日记中补记或查看其他记录。")
                } else { timeline(entries) }
            } else if let error {
                NevenActionIcon.warning.label(error)
            } else if let preview {
                Text(label).foregroundStyle(.secondary)
                timeline(preview)
                Text(example ? "示例只用于展示，不会保存。记录一条笔记后，可以再来预览。" :
                     "仅预览本机记录，不含聊天和日历。不会保存或发送给 AI。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(22)
        .frame(width: 458)
        .task {
            guard savedDay == nil else { return }
            let now = Date()
            let enabled = DiarySettings.enabled(.standard)
            do {
                for offset in [-1, 0] {
                    guard let date = DiaryBrowser.calendar.date(byAdding: .day, value: offset, to: now) else { continue }
                    let items = try await documents.previewCaptures(on: date, enabled: enabled)
                    if !items.isEmpty {
                        label = (offset == 0 ? "今天" : "昨天") + " · " + String(items.count) + " 条"
                        preview = items
                        return
                    }
                }
                label = "日记示例 · 昨天和今天暂无可预览的本机记录"
                example = true
                preview = [
                    JournalItem(section: .work, text: "记下笔记「产品评审的三个反馈」", minuteOfDay: 570),
                    JournalItem(section: .work, text: "完成任务「发出新版原型」", minuteOfDay: 860),
                    JournalItem(section: .life, text: "用手表记录「周末去花市买薄荷」", minuteOfDay: 1100)
                ]
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    private func timeline(_ items: [JournalItem]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(item.timeLabel ?? "").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 50, alignment: .trailing)
                        Text(item.sentence).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.section.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(14)
        }
        .frame(height: min(276, max(116, CGFloat(items.count) * 38 + 14)))
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }
}
