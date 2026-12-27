import Foundation

/// The board owns the entire uncommitted batch. Only the visible destinations
/// become filing decisions. An absent decision always means leave it alone.
struct FilingBoardPlan {
    struct Folder: Identifiable {
        let id: String
        let name: String
        let appearance: TopicAppearance?
    }

    private(set) var folders = [Folder]()
    private(set) var visible = [String]()
    private(set) var additions = [SidebarAddition]()
    private(set) var decisions = [Int: FilingDecision]()
    private(set) var selectedTasks = Set<FilingTask>()
    private(set) var selectedDates = Set<Int>()
    private var ids = [Int: UUID]()

    init() {}

    init(_ result: InsightAnalysis, items: [InboxClassificationItem]) {
        let byKey = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        folders = zip(result.targets, result.input.topics).map {
            Folder(id: $0, name: $1.name, appearance: byKey[$0]?.appearance)
        }
        ids = result.records.mapValues(\.id)
        var counts = [String: Int]()
        let eligible = result.suggestedTopics
        for choice in result.output.choices where eligible.contains(choice.entry) {
            guard result.targets.indices.contains(choice.topic), ids[choice.entry] != nil else { continue }
            let key = result.targets[choice.topic]
            decisions[choice.entry] = .topic(key)
            counts[key, default: 0] += 1
        }
        // Base order is fixed for this preview, even if the largest folder changes.
        visible = folders.map(\.id).filter { counts[$0] != nil }
            .sorted { counts[$0, default: 0] > counts[$1, default: 0] }
        if visible.isEmpty { visible = folders.prefix(4).map(\.id) }
    }

    var changeCount: Int { Set(decisions.keys).union(selectedDates).count + selectedTasks.count }
    var trashCount: Int { decisions.values.filter { if case .trash = $0 { return true }; return false }.count }
    var conversionCount: Int { decisions.values.filter { $0 == .task }.count }
    var filingOnly: Bool { selectedDates.isEmpty && selectedTasks.isEmpty && trashCount == 0 && conversionCount == 0 }

    func extraActionLabel(_ index: Int) -> String? {
        if selectedDates.contains(index) { return "日期" }
        if selectedTasks.contains(where: { $0.source == ids[index] }) { return "另建任务" }
        return nil
    }

    mutating func show(_ key: String) {
        if !visible.contains(key), folders.contains(where: { $0.id == key }) { visible.append(key) }
    }

    mutating func add(_ draft: SidebarAddition) {
        let key = draft.id.uuidString
        additions.append(draft)
        folders.append(Folder(id: key, name: draft.name, appearance: nil))
        show(key)
    }

    mutating func move(_ index: Int, to decision: FilingDecision?) {
        guard let id = ids[index] else { return }
        if case .topic(let key) = decision {
            guard folders.contains(where: { $0.id == key }) else { return }
            show(key)
        } else {
            // Returning a row to the tray cancels all proposed side effects.
            selectedDates.remove(index)
            selectedTasks = selectedTasks.filter { $0.source != id }
        }
        decisions[index] = decision
    }

    mutating func toggle(_ task: FilingTask) {
        if !selectedTasks.insert(task).inserted { selectedTasks.remove(task) }
    }

    mutating func toggleDate(_ index: Int) {
        if !selectedDates.insert(index).inserted { selectedDates.remove(index) }
    }
}
