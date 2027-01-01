import Foundation

@main
struct RecallSourceCacheTests {
    static func sameBuffer(_ lhs: [RecallSource], _ rhs: [RecallSource]) -> Bool {
        lhs.withUnsafeBufferPointer { left in
            rhs.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
        }
    }

    @MainActor
    static func main() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let next = now.addingTimeInterval(7200)
        let day = RecallSearch.day(now, calendar: calendar)
        // A cold query may have many timestamps on one local day. Preserve
        // the full text even when the hundredth character is a joined emoji.
        let heading = String(repeating: "字", count: 99) + "👩‍💻"
        let times = [now, now.addingTimeInterval(30), next]
        let entries = times.map { date in
            Capture(id: UUID(), text: heading + "尾", kind: .task, createdAt: date,
                    completed: false, updatedAt: date, taskMarkdown: "下一行")
        }
        let cold = RecallCorpus(records: entries, catalog: .init(), pending: [])
        let coldCache = RecallSourceCache()
        for offset in [0, 8 * 3600] {
            var zone = calendar
            zone.timeZone = TimeZone(secondsFromGMT: offset)!
            let sources = coldCache.sources(for: cold, now: now, calendar: zone)
            precondition(sources.map(\.day) == times.map { RecallSearch.day($0, calendar: zone) })
            precondition(sources.allSatisfy { $0.title == heading && $0.detail == "尾\n下一行" })
        }
        let task = Capture(id: UUID(), text: "花市买玫瑰", kind: .task, createdAt: now, dueDate: now,
                           completed: false, updatedAt: now, dueDateIsManual: true, taskMarkdown: "红色")
        let note = Capture(id: UUID(), text: "仅限笔记", kind: .thought, createdAt: now, completed: false, updatedAt: now)
        let link = Capture(id: UUID(), text: "攻略", kind: .article, link: URL(string: "https://example.org"),
                           createdAt: now, completed: false, updatedAt: now)
        let line = CaptureBrowseCatalog.DiaryAddition(id: UUID(), day: day, section: "生活", minute: 900, sentence: "逛花市")
        let group = InboxClassificationSection(id: "group", name: "工作",
            items: [.init(id: "a", name: "准备"), .init(id: "b", name: "采购")])
        let key = CaptureCategory.task.rawValue
        var catalog = CaptureBrowseCatalog(diary: [day: [line.line]], sections: [key: [group]],
                                          memberships: [key: [task.id.uuidString: "a"]])
        var pending = [line]
        var rows = [task, note, link]
        var focus = RecallFocus(ids: [task.id, note.id, line.id], selectedID: task.id)
        func snapshot() -> RecallCorpus { .init(records: rows, catalog: catalog, pending: pending, focus: focus) }
        let cache = RecallSourceCache()
        @discardableResult
        func check(_ scope: RecallScope = .all, at date: Date? = nil, line: UInt = #line) -> [RecallSource] {
            let data = snapshot()
            let result = cache.sources(for: data, now: date ?? now, calendar: calendar, scope: scope)
            precondition(result == data.sources(now: date ?? now, calendar: calendar, scope: scope), "stale sources", line: line)
            return result
        }

        let full = check()
        precondition(full.count == 4 && sameBuffer(full, check(at: now.addingTimeInterval(50))))
        let limited = RecallSourceCache(byteLimit: 32)
        let uncached = limited.sources(for: snapshot(), now: now, calendar: calendar)
        precondition(uncached == full && !sameBuffer(uncached, limited.sources(for: snapshot(), now: now, calendar: calendar)))
        precondition(check(.page).map(\.id) == [task.id, note.id])
        precondition(check(.selection).map(\.id) == [task.id])
        focus.selectedID = note.id
        precondition(check(.selection).map(\.id) == [note.id])
        focus.kind = .diary
        precondition(check(.page).map(\.id) == [line.id] && check(.selection).isEmpty)
        for kind in RecallSource.Kind.allCases { check(.kind(kind)) }
        precondition(sameBuffer(full, check()))
        cache.clear()
        precondition(!sameBuffer(full, check()))
        precondition(!full[0].overdue && check(at: next)[0].overdue)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        precondition(check()[0].day != full[0].day)

        catalog.sections[key]![0].items[0].name = "预订"
        precondition(check()[0].topic == "工作 / 预订")
        catalog.memberships[key]![task.id.uuidString] = "b"
        precondition(check()[0].topic == "工作 / 采购")
        rows[0].topicAssignment = .init(category: .task, topicID: "a", changedAt: now)
        precondition(check()[0].topic == "工作 / 预订")
        catalog.membershipDates = [key: [task.id.uuidString: next]]
        precondition(check()[0].topic == "工作 / 采购")
        // Equal timestamp, ID and row count are insufficient to validate a cached record.
        rows[0].taskMarkdown = "改为白色"
        rows[0].dueDate = nil
        rows[1].noteMarkdown = "更正正文"
        rows[2].link = URL(string: "https://example.net")
        check()
        // Inferred dates are stripped from display titles. Manual dates and
        // generated file names must keep the original title, even at the same revision.
        let raw = "明天买玫瑰"
        rows[0].text = raw
        rows[0].dueDate = CaptureClassifier.dueDate(in: raw, capturedAt: now)
        rows[0].dueDateIsManual = false
        precondition(check()[0].title == "买玫瑰")
        rows[0].attachment = .files([URL(fileURLWithPath: "/" + raw)])
        precondition(check()[0].title == raw)
        rows[0].attachment = nil
        precondition(check()[0].title == "买玫瑰")
        rows[0].dueDateIsManual = true
        precondition(check()[0].title == raw)
        rows[0].manualPrecision = .period("晚上")
        precondition(check()[0].dueTime == " 晚上")
        rows[0].completed = true
        rows[0].taskCompletedAt = next
        check()
        rows[0].archivedTaskStatus = .abandoned
        rows.swapAt(1, 2)
        check()
        rows[1].quickMemoText = "改成笔记"
        rows[2].noteMarkdown = nil
        rows[2].collectionNote = "旧版字段"
        check()
        rows[2].collectionNote = "修订旧版字段"
        rows[1].quickMemoText = "修订笔记\n原文路径"
        let edited = check()
        precondition(edited[0].title == "修订笔记" && edited[0].detail.contains("原文路径"))
        precondition(edited[1].detail.contains("修订旧版字段"))
        pending.append(.init(id: UUID(), day: day, section: "随记", minute: nil, sentence: "未同步"))
        check()
        catalog.diary = [:]
        check()
        pending.removeFirst()
        check()
        focus = .init(ids: [note.id], selectedID: note.id, kind: .note)
        check(.page, at: next)
        focus.ids = [link.id]
        precondition(check(.page, at: next).map(\.id) == [link.id])
        precondition(check(.selection, at: next).isEmpty)
        focus.selectedID = link.id
        check(.selection, at: next)
        check(.all, at: next)
        print("PASS follow-up reuse, scope isolation, local dates, filing, revisions, pending diary")

        // Two real stores at the same revision, with matching IDs but different content.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = CaptureStore(fileURL: folder.appendingPathComponent("first.json"))
        let second = CaptureStore(fileURL: folder.appendingPathComponent("second.json"))
        func live(_ store: CaptureStore) -> RecallCorpus {
            RecallCorpus(store: store, catalog: .init(), pending: [], focus: .init())
        }
        first.add("第一份", id: task.id, capturedAt: now, kindOverride: .thought)
        second.add("第二份", id: task.id, capturedAt: now, kindOverride: .thought)
        precondition(first.recordsRevision == second.recordsRevision)
        let initial = cache.sources(for: live(first))
        precondition(initial.first?.title == "第一份" && sameBuffer(initial, cache.sources(for: live(first))))
        precondition(cache.sources(for: live(second)).first?.title == "第二份")
        second.add("新增", id: note.id, capturedAt: next, kindOverride: .thought)
        precondition(cache.sources(for: live(second)).count == 2)
        var revised = second.records.first { $0.id == task.id }!
        revised.text = "修改"
        precondition(second.update(revised))
        let data = live(second)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return cache.sources(for: data)
        }.value
        precondition(cancelled.isEmpty && cache.sources(for: data) == data.sources())
        precondition(second.delete(task.id) && cache.sources(for: live(second)).map(\.id) == [note.id])
        let stores = [live(first), live(second)]
        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<20 {
                group.addTask {
                    let source = stores[index % stores.count]
                    return cache.sources(for: source, now: now) == source.sources(now: now)
                }
            }
            for await correct in group { precondition(correct) }
        }
        print("PASS cache eviction, concurrent requests, separate stores, inserts, edits, cancellation and deletes")
    }
}
