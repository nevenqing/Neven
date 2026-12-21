import Foundation

@main @MainActor
struct JournalLocalTimelineTest {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = "2025-04-15"
        let date = DiaryBrowser.date(day)!
        func record(_ text: String, _ kind: CaptureKind, hour: Int, origin: CaptureOrigin? = nil) -> Capture {
            let time = DiaryBrowser.calendar.date(byAdding: .hour, value: hour, to: date)!
            return Capture(id: UUID(), text: text, kind: kind, link: nil, createdAt: time, dueDate: nil,
                           completed: false, updatedAt: time, origin: origin)
        }
        var task = record("交付文档", .task, hour: -12)
        task.completed = true
        task.taskCompletedAt = date.addingTimeInterval(12 * 3600)
        var missing = record("没有完成时间", .task, hour: 7)
        missing.completed = true
        missing.dueDate = date
        var archived = task
        archived.archivedTaskStatus = .abandoned
        let note = record("散步\n不复制正文", .thought, hour: 8, origin: .watchVoice)
        let other = record("散步", .thought, hour: 9)
        let saved = record("https://example.org/path?key=private", .article, hour: 0)
        var records = [task, missing, archived, note, note, other, saved,
                       record("次日", .thought, hour: 24), record("历史", .thought, hour: 10, origin: .flomo)]
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            let store = JournalDocumentStore(directory: dir)
            do {
                try await store.importLocalTimeline(day: day)
                preconditionFailure("unavailable storage must not become an empty diary")
            } catch is IdeaSortFailure {}
            store.localRecords = { records }
            store.localSection = { $0.category == .task ? .work : nil }
            try await store.importLocalTimeline(day: day)
            let first = store.days[day]!
            precondition(first.items.map(\.timeLabel) == ["00:00", "08:00", "09:00", "12:00"])
            precondition(first.items[1].text == "用手表记录「散步」" && first.items.last?.text.contains("交付文档") == true)
            precondition(first.items.last?.section == .work && first.items[1].section == .life)
            let sourceID = first.items[1].evidence[0].source.rawValue
            precondition(sourceID == "手表录音" && DiaryBrowser.sourceLabel("随手记") == "Dot清单")
            precondition(DiaryBrowser.sourceLabel("微信") == "微信")
            precondition(DiaryBrowser.matches(["手表录音"], day: day, sentence: first.items[1].text,
                                              time: nil, section: "生活", sources: [sourceID]))
            let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
            precondition(!json.contains("不复制正文") && !json.contains("private"))
            store.edit(day) { page in
                page.items[1].text = "用户改过"
                page.items.removeLast()
            }
            records[3].text = "改了标题"
            records.append(record("迟到", .thought, hour: 16))
            let loaded = JournalDocumentStore(directory: dir)
            loaded.localRecords = { records }
            try await loaded.importLocalTimeline(day: day)
            try await loaded.importLocalTimeline(day: day)
            let updated = loaded.days[day]!
            precondition(updated.items.count == 3 && updated.items[1].text == "用户改过")
            precondition(updated.pending.count == 1 && updated.pending[0].text.contains("迟到"))
        }
        let suite = "DiaryActivities." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let combined = JournalDocumentStore(directory: dir.appendingPathComponent("mixed"))
        var watchTask = record("交付文档", .task, hour: 7, origin: .watchVoice)
        watchTask.originalTaskInput = "下午需要交付文档"
        var local = [watchTask, note, saved, other, task]
        combined.localRecords = { local }
        var chatReads = 0
        let chat = WeChatJournalStore(directory: dir.appendingPathComponent("chats"), documents: combined,
                                     readArchive: false) { _ in
            chatReads += 1
            return .init(messages: [], latest: nil, coverage: "完整")
        } writeEvents: { _ in preconditionFailure("不应把本机记录发给模型") }
        let schedule = WeChatJournalSchedule(defaults: defaults, store: chat,
            now: { date.addingTimeInterval(36 * 3600) }, localJournalSourcesEnabled: true, refreshFeishu: { _ in true })
        schedule.setEnabled(true)
        schedule.setSources(.both)
        schedule.setStartMinute(30)
        _ = await schedule.processNextDay()
        let mixed = combined.days[day]!
        precondition(chatReads == 1 && mixed.items.count == 5 && mixed.generation != nil)
        precondition(mixed.items[1].text.contains("下午需要交付文档"))
        precondition(mixed.items.allSatisfy { $0.evidence.first?.localOnly == true })
        precondition(Set(mixed.items.compactMap { $0.evidence.first?.source.rawValue }) == Set(DiarySettings.captures.map(\.rawValue)))
        defaults.set(false, forKey: DiarySettings.key(.note))
        local.append(record("关掉后不写入", .thought, hour: 14))
        local.append(record("离线的录音", .thought, hour: 13, origin: .watchVoice))
        await schedule.supplementDelayedCaptures()
        let delta = try await schedule.supplementYesterday()
        precondition(delta == 0 && chatReads == 1 && combined.days[day]?.items.count == 6)
        let appointment = JournalCalendarPlan(title: "交付文档", start: date.addingTimeInterval(12 * 3600), allDay: false, work: true)
        let plans = [appointment, appointment,
                     .init(title: "郊游", start: date, allDay: true, work: false),
                     .init(title: "次日", start: date.addingTimeInterval(86400), allDay: false, work: true)]
        for _ in 0..<2 {
            try await combined.importLocalTimeline(day: day, enabled: [.calendar], plans: plans)
        }
        let merged = combined.days[day]!
        precondition(merged.items.count == 8 && merged.timelineItems.count == 7)
        precondition(merged.timelineItems.contains { $0.text == "日历安排「郊游」" && $0.minuteOfDay == nil })
        precondition(merged.timelineItems.contains { $0.text == "完成任务「交付文档」" && $0.evidence.count == 2 })
        var repeatTitle = merged
        repeatTitle.addCalendarPlans([.init(title: "交付文档", start: date.addingTimeInterval(16 * 3600),
                                           allDay: false, work: true)], day: day)
        let keys = repeatTitle.items.flatMap(\.evidence).filter { $0.title == "交付文档" }.map(\.key)
        precondition(keys.count == 2 && Set(keys).count == 2)
        let createdStore = JournalDocumentStore(directory: dir.appendingPathComponent("created"))
        var created = record("下午跟进", .task, hour: 8)
        created.completed = true
        created.taskCompletedAt = date.addingTimeInterval(10 * 3600)
        createdStore.localRecords = { [created] }
        for _ in 0..<2 { try await createdStore.importLocalTimeline(day: day) }
        let taskRows = createdStore.days[day]!.timelineItems
        precondition(taskRows.map(\.timeLabel) == ["08:00", "10:00"])
        precondition(Set(taskRows.map(\.id)).count == 2)
        let sameTitle = record("下午跟进", .task, hour: 8)
        for row in taskRows {
            precondition(DiaryJourney.original(row.id, day: day, records: [sameTitle, created]) == created.id)
            precondition(DiaryJourney.original(row.id, day: day, records: [sameTitle]) == nil)
        }
        precondition(taskRows.allSatisfy { DiaryLens.records.accepts($0.evidence.map { $0.source.rawValue }) })
        let arrival = date.addingTimeInterval(23 * 3600)
        func visit(_ end: Date, since: Date? = nil) -> CaptureBrowseCatalog.DiaryAddition? {
            .visit(arrival: arrival, departure: end, place: "公园", since: since ?? date, now: date.addingTimeInterval(36 * 3600))
        }
        precondition(visit(.distantFuture) == nil && visit(arrival.addingTimeInterval(300)) == nil)
        precondition(visit(arrival.addingTimeInterval(7200), since: arrival.addingTimeInterval(1)) == nil)
        let stop = visit(arrival.addingTimeInterval(7200))!
        precondition(stop.day == day && stop.minute == 1380 && stop.line.sources == ["地点停留"])
        for _ in 0..<2 {
            precondition(combined.acceptMobileEntry(stop.id, day: stop.day, section: stop.section,
                                                     minute: stop.minute, text: stop.sentence, source: stop.source))
        }
        let reopened = JournalDocumentStore(directory: dir.appendingPathComponent("mixed"))
        let page = reopened.days[day]!
        precondition(page.timelineItems.count == 8 && page.acceptedMobileEntries == [stop.id])
        precondition(page.items.last?.evidence.first?.localOnly == true)
        let clips = DayRecordingDigest.entries("我们确定了下周的产品方案。我明天把报价发给客户。我明天把报价发给客户。今天不用提交了。", at: arrival)
        precondition(clips.count == 2 && clips.last?.suggestedTask == true && clips.first?.suggestedTask == nil)
        let suggestion = clips.last!
        precondition(suggestion.line.suggestedTask == true && suggestion.section == "工作")
        for _ in 0..<2 {
            precondition(reopened.acceptMobileEntry(suggestion.id, day: day, section: suggestion.section, minute: suggestion.minute,
                text: suggestion.sentence, source: suggestion.source, suggestedTask: suggestion.suggestedTask))
        }
        let after = JournalDocumentStore(directory: dir.appendingPathComponent("mixed")).days[day]!
        precondition(after.timelineItems.filter { $0.suggestedTask == true }.count == 1)
        let ambientSaved = after.items.first { $0.id == suggestion.id }!
        precondition(ambientSaved.evidence.first?.localOnly == true && ambientSaved.evidence.first?.source.rawValue == "全天记录")
        precondition(DayRecordingDigest.taskID(ambientSaved.id) == DayRecordingDigest.taskID(suggestion.id))
        try testJourney(date, dir: dir, stop: stop)
        print("通过：全天记录摘录、建议去重、仅本地整理、重启后保留待确认状态。")
        print("通过：聊天与本机同跑、离线表端任务、按来源关闭、日历计划合并、跨日地点停留、重启不重复。")
        print("通过：无模型本地日记、同名条目、手表转写、真实完成时间、重跑不覆盖与手改保护。")
    }

    private static func testJourney(_ date: Date, dir: URL, stop: CaptureBrowseCatalog.DiaryAddition) throws {
        typealias Line = DiaryBrowser.Line
        func line(_ time: String?, _ sources: [String] = ["全天记录"]) -> Line {
            Line(id: UUID(), time: time, section: "生活", sentence: "讨论了旅行计划。", sources: sources, supplemental: false)
        }
        let location = CaptureBrowseCatalog.DiaryAddition.visit(arrival: date.addingTimeInterval(36000),
            departure: date.addingTimeInterval(41400), place: "花园", since: date, now: date.addingTimeInterval(50000),
            cell: .init(latitudeHundredths: 3123, longitudeHundredths: 12147))!
        let directory = dir.appendingPathComponent("journey")
        let store = JournalDocumentStore(directory: directory)
        let ok = store.acceptMobileEntry(location.id, day: location.day, section: location.section, minute: location.minute,
                                         text: location.sentence, source: location.source, visit: location.visit)
        let saved = JournalDocumentStore(directory: directory).days[location.day]?.items.first
        precondition(ok && saved?.visit == location.visit && saved?.evidence.first?.localOnly == true)
        let json = try JSONEncoder().encode(location.line)
        let decoded = try JSONDecoder().decode(Line.self, from: json)
        precondition(decoded.visit?.cell == location.visit?.cell && stop.line.visit?.cell == nil)
        var legacy = decoded
        legacy.visit = nil
        let voice = line("10:00"), mark = line("11:29", ["手表录音"]), end = line("11:30")
        let early = line("09:59"), vague = line("上午"), unknown = line(nil)
        let chat = line("10:30", ["飞书", "微信"]), plan = line("10:40", ["苹果日历"])
        let journey = DiaryJourney(lines: [early, voice, legacy, chat, mark, end, vague, unknown])
        precondition(journey.chats.map(\.id) == [chat.id] && journey.stops.first?.place == "花园")
        precondition(journey.stops.first?.coordinate == nil)
        precondition(journey.blocks.filter { $0.stop != nil }.flatMap(\.lines).map(\.id) == [voice.id, mark.id])
        precondition(journey.blocks.filter { $0.stop == nil }.flatMap(\.lines).map(\.id) == [early.id, end.id, vague.id, unknown.id])
        let overlap = CaptureBrowseCatalog.DiaryAddition.visit(arrival: date.addingTimeInterval(39600),
            departure: date.addingTimeInterval(45000), place: "公园", since: date, now: date.addingTimeInterval(50000))!
        let mixed = DiaryJourney(lines: [decoded, overlap.line, plan, mark, voice])
        precondition(mixed.stops.first?.coordinate != nil)
        precondition(mixed.blocks.filter { $0.stop != nil }.flatMap(\.lines).map(\.id) == [voice.id])
        let next = DiaryBrowser.key(date.addingTimeInterval(86400))
        let carry = DiaryJourney.carryOver(day: next) { $0 == stop.day ? [stop.line] : [] }
        let afterMidnight = DiaryJourney(lines: [line("00:30"), line("01:00")], carry: carry)
        precondition(afterMidnight.blocks.first?.recordingCount == 1 && afterMidnight.blocks.last?.stop == nil)
        precondition(DiaryLens.chat.accepts(chat.sources) && !DiaryLens.records.accepts(chat.sources))
        precondition(DiaryLens.records.accepts(mark.sources) && !DiaryLens.records.accepts(voice.sources))
        precondition(DiaryLens.records.accepts([]) && !DiaryLens.records.accepts(plan.sources))
        print("通过：三视图、地点元数据往返、旧版停留、交叠与跨日、计划和时段不推断位置。")
    }
}
