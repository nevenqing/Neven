import Foundation

@MainActor
extension WorkspaceAIScope {
    func title(in classifications: InboxClassificationStore) -> String? {
        switch self {
        case .all: "全部记录"
        case .list(let category, let id, let query, let time):
            if let category {
                category.label + " › " + classifications.title(in: category, selection: id)
                    + (time.map { " · " + $0 } ?? "") + (query.isEmpty ? "" : " · 搜索结果")
            } else {
                query.isEmpty ? "全部记录" : "全部记录 › 搜索结果"
            }
        case .noteSelection: "笔记 › 已选"
        case .clipboard: "剪贴板历史"
        case .trash: "最近删除"
        case .module(let category): "全部" + category.label
        case .section(let category, let id):
            classifications.sections(in: category).first { $0.id == id }.map { category.label + " / " + $0.name }
        case .classification(let category, let id):
            classifications.sections(in: category).lazy.compactMap { section in
                section.items.first { $0.id == id }.map { category.label + " / " + section.name + " / " + $0.name }
            }.first
        case .selected(let category, _): category.label + " / 选中记录"
        }
    }

    func records(from records: [Capture], list: [Capture], in classifications: InboxClassificationStore) -> [Capture]? {
        switch self {
        case .all: return records
        case .list: return list
        case .noteSelection(let ids): return records.filter { $0.category == .idea && ids.contains($0.id) }
        case .module(let category): return records.filter { $0.category == category }
        case .selected(let category, let id):
            return records.first { $0.category == category && $0.id == id }.map { [$0] }
        case .classification(let category, let id):
            guard classifications.hasItem(id, in: category) else { return nil }
            return classifications.records(records, in: category, selection: id, now: Date(), calendar: .current)
        case .section(let category, let id):
            guard let section = classifications.sections(in: category).first(where: { $0.id == id }) else { return nil }
            let topics = Set(section.items.filter { $0.smart == nil }.map(\.id))
            let filters = section.items.compactMap(\.smart)
            let dates = InboxSmartFilter.DateRanges(now: Date(), calendar: .current)
            return records.filter { record in
                guard record.category == category else { return false }
                let topic = classifications.topicID(for: record)
                return topic.map(topics.contains) == true || filters.contains {
                    $0.category == category && $0.matches(record, hasTopic: topic != nil, dates: dates)
                }
            }
        case .clipboard, .trash: return []
        }
    }
}
