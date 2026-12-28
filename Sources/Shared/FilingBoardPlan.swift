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
    private var counterparts = [Int: Int]()

    // Undoing a pending deletion should also restore that row's in-progress
    // edits, without rolling back changes made to other rows in the meantime.
    private struct Suspended {
        let decision: FilingDecision?
        let tasks: Set<FilingTask>
        let date: Bool
    }
    private var suspended = [Int: Suspended]()

    init() {}

    init(_ result: InsightAnalysis, items: [InboxClassificationItem]) {
        let byKey = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        folders = zip(result.targets, result.input.topics).map {
            Folder(id: $0, name: $1.name, appearance: byKey[$0]?.appearance)
        }
        ids = result.records.mapValues(\.id)
        for choice in result.output.choices where choice.duplicate >= 0 {
            guard let row = result.records[choice.entry], let other = result.records[choice.duplicate],
                  row.id != other.id, row.category != .task, row.sameFilingContent(as: other) else { continue }
            counterparts[choice.entry] = choice.duplicate
            if counterparts[choice.duplicate] == nil { counterparts[choice.duplicate] = choice.entry }
        }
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
    var trashCount: Int { suspended.count }
    var conversionCount: Int { decisions.values.filter { $0 == .task }.count }
    var filingOnly: Bool { selectedDates.isEmpty && selectedTasks.isEmpty && trashCount == 0 && conversionCount == 0 }

    func isMarkedForDeletion(_ index: Int) -> Bool { suspended[index] != nil }

    func isKeptForDuplicate(_ index: Int) -> Bool {
        guard let other = counterparts[index] else { return false }
        return isMarkedForDeletion(other) || suspended.keys.contains { counterparts[$0] == index }
    }

    mutating func toggleTrash(_ index: Int) {
        guard let id = ids[index] else { return }
        if let previous = suspended.removeValue(forKey: index) {
            decisions[index] = previous.decision
            if previous.date { selectedDates.insert(index) }
            selectedTasks.formUnion(previous.tasks)
            return
        }
        guard !isKeptForDuplicate(index) else { return }
        let tasks = selectedTasks.filter { $0.source == id }
        suspended[index] = Suspended(decision: decisions[index], tasks: tasks, date: selectedDates.remove(index) != nil)
        selectedTasks.subtract(tasks)
        decisions[index] = .trash(keeping: counterparts[index].flatMap { ids[$0] })
    }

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
        // Drag targets cannot request a deletion.
        if case .trash = decision { return }
        if case .topic(let key) = decision {
            guard folders.contains(where: { $0.id == key }) else { return }
            if isMarkedForDeletion(index) { toggleTrash(index) }
            show(key)
        } else {
            // Returning a row to the tray cancels all proposed side effects.
            suspended[index] = nil
            selectedDates.remove(index)
            selectedTasks = selectedTasks.filter { $0.source != id }
        }
        decisions[index] = decision
    }

    mutating func toggle(_ task: FilingTask) {
        guard !suspended.keys.contains(where: { ids[$0] == task.source }) else { return }
        if !selectedTasks.insert(task).inserted { selectedTasks.remove(task) }
    }

    mutating func toggleDate(_ index: Int) {
        guard !isMarkedForDeletion(index) else { return }
        if !selectedDates.insert(index).inserted { selectedDates.remove(index) }
    }
}
