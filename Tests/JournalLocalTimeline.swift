import Foundation

@main @MainActor
struct JournalLocalTimelineTest {
    private static func daylight() {
        precondition(DiaryLight.at(0) == DiaryLight.at(1440))
        precondition(DiaryLight.reading("跨日") == .midnight)
        precondition(DiaryLight.reading("傍晚") == DiaryLight.at(1038))
        precondition(DiaryLight.reading("傍晚", after: 1140) == DiaryLight.at(1140))
        precondition(DiaryLight.reading("凌晨", after: 350) == DiaryLight.at(350))
        precondition(DiaryLight.reading("晚上")?.night == true)
        precondition(DiaryLight.reading(nil) == nil && DiaryLight.reading("25:00") == nil)
        var switches = 0
        for minute in 0..<1440 {
            let a = DiaryLight.at(minute), b = DiaryLight.at(minute + 1)
            if a.night != b.night { switches += 1 }
            precondition(abs(a.luminance - b.luminance) < 0.04)
            for dark in [true, false] {
                let dial = a.clock(dark: dark, contrast: false)
                let next = b.clock(dark: dark, contrast: false)
                precondition(abs(dial.luminance - next.luminance) < 0.03)
                precondition((dial.night ? 1.05 / (dial.luminance + 0.05) : (dial.luminance + 0.05) / 0.05) >= 4.5)
                for contrast in [true, false] {
                    let paper = a.paper(dark: dark, contrast: contrast)
                    let ratio = paper.night ? 1.05 / (paper.luminance + 0.05) : (paper.luminance + 0.05) / 0.05
                    precondition(paper.night == a.night && ratio >= 7)
                }
            }
        }
        precondition(switches == 2)
        let gold = DiaryLight.at(1038), blue = DiaryLight.at(1122)
        var path = DiaryLightPath()
        path.append(gold, from: 0, to: 60)
        path.append(gold, from: 92, to: 140)
        path.append(blue, from: 140 + DiaryLightPath.transition, to: 740)
        path.append(.midnight, from: 790, to: 855)
        precondition(path.sample(-90) == gold && path.sample(140) == gold)
        precondition(path.sample(260) == blue && path.sample(739) == blue)
        precondition(path.sample(790) == .midnight && path.sample(900) == .midnight)
        let positions = (140...260).map { path.sample(CGFloat($0)) }
        var dawn = DiaryLightPath()
        dawn.append(blue, from: -60, to: 0)
        dawn.append(gold, from: DiaryLightPath.transition, to: 230)
        for i in positions.indices.dropFirst() {
            precondition(abs(positions[i - 1].luminance - positions[i].luminance) < 0.02)
            let reverse = dawn.sample(DiaryLightPath.transition - CGFloat(i))
            precondition(abs(reverse.luminance - positions[i].luminance) < 0.00001)
        }
        var seam = DiaryLightPath()
        seam.append(.midnight, from: -130, to: -20)
        seam.append(.midnight, from: 15, to: 34)
        seam.append(gold, from: 122, to: 158)
        precondition(seam.sample(0) == .midnight && seam.sample(34) == .midnight)
        print("PASS 1440 minutes, day/night contrast, continuous gradients, long paragraphs and midnight seam")
    }
    private static func calendarSync(day: String, date: Date, dir: URL) async throws {
        let choice = DiaryCalendarChoice(provider: .feishu)
        let both = choice.toggling("team@calendar")
        precondition(choice.toggling("primary") == choice && !both.toggling("../invalid").valid)
        let api = FeishuAPI(openID: "ou_test") { method, path, _, _ in
            precondition(method == "GET")
            if path.hasSuffix("/calendars") {
                return ["calendar_list": [
                    ["role":"reader", "calendar_id":"team@calendar", "summary":"团队"],
                    ["role":"free_busy_reader", "calendar_id":"busy", "summary":"仅忙闲"]
                ]]
            }
            precondition(path.hasSuffix("/primary/events/instance_view") || path.hasSuffix("/team@calendar/events/instance_view"))
            let stamp = ["timestamp":String(Int(date.timeIntervalSince1970) + 36000)]
            let rows: [[String: Any]] = [
                ["summary":"产品评审", "start_time":stamp],
                ["summary":"团队例会", "start_time":stamp],
                ["summary":"已拒绝", "start_time":stamp, "self_rsvp_status":"decline"],
                ["summary":"已取消", "start_time":stamp, "status":"cancelled"],
                ["summary":"节日", "start_time":["date":day]]
            ]
            return ["items":rows]
        }
        let reader = FeishuCalendarReader(api: api)
        let books = try await reader.calendars()
        precondition(books.map(\.id) == ["primary", "team@calendar"])
        let plans = try await reader.plans(date, choice: both)
        var page = JournalDay(manuallyEdited: true)
        page.addCalendarPlans(plans, day: day)
        page.addCalendarPlans(plans, day: day)
        precondition(page.pending.isEmpty)
        precondition(page.items.count == 3 && page.items.filter { $0.timeLabel == "10:00" }.count == 2)
        precondition(page.items.allSatisfy { $0.evidence.first?.source.rawValue == "飞书日历" })
        page.items[0].text = "自己写的内容"
        page.items.removeLast()
        page.addCalendarPlans(plans, day: day, replacing: true)
        precondition(page.items.count == 2)
        page.addCalendarPlans([], day: day, replacing: true)
        precondition(page.items.map(\.text) == ["自己写的内容"])
        let folder = dir.appendingPathComponent("pair")
        let mac = CaptureFolderExchange(folder: folder, localDirectory: dir.appendingPathComponent("mac"), deviceID: UUID())
        let phone = CaptureFolderExchange(folder: folder, localDirectory: dir.appendingPathComponent("phone"), deviceID: UUID())
        var catalog = CaptureBrowseCatalog()
        catalog.calendarBooks = books
        catalog.calendarChoice = both
        _ = try mac.exchange(CaptureDocument(), localBrowseCatalog: catalog)
        let received = try phone.exchange(CaptureDocument(), localBrowseCatalog: nil)
        precondition(received.browseCatalog?.calendarBooks == books && received.browseCatalog?.calendarChoice == both)
        let apple = both.choosing(.apple)
        _ = try phone.exchange(CaptureDocument(), localBrowseCatalog: nil, mobileCalendar: apple)
        let returned = try mac.exchange(CaptureDocument(), localBrowseCatalog: catalog)
        precondition(returned.browseCatalog?.calendarChoice == apple)
    }

    private static func continuousDiary() {
        let today = "2027-01-01"
        let yesterday = "2026-12-31"
        let dates: Set<String> = [yesterday, "2026-12-22", "2026-12-10", "2026-11-02"]
        let all = DiaryReading.days(dates, today: today, selected: "2026-12-30", includeEmpty: true)
        precondition(all == [today, yesterday, "2026-12-30", "2026-12-22", "2026-12-10", "2026-11-02"])
        precondition(DiaryReading.monthStarts(all) == [yesterday, "2026-11-02"])
        precondition(DiaryReading.monthStarts(["2026-12-20", "2026-12-19"]).isEmpty)
        var partial = CaptureBrowseCatalog.DiaryStatus(waitingForWeChat: false, waitingForFeishu: false,
                                                     latestWeChatDay: nil, waitingForLocal: true)
        precondition(partial.readingStatus(hasRecords: true) == "部分来源待补全")
        precondition(partial.readingStatus(hasRecords: false) == "本机日记待生成")
        partial.requiresFeishuLogin = true
        precondition(partial.readingStatus(hasRecords: true).contains("飞书需重新授权"))
        precondition(DiaryReading.days(dates, today: today, selected: today, includeEmpty: false) == dates.sorted(by: >))
        let week = DiaryReading.week(of: DiaryBrowser.date(today)!).map(DiaryBrowser.key)
        precondition(week.count == 7 && week.first == "2026-12-28" && week.last == "2027-01-03")
        var reading = DiaryReading()
        reading.open(today)
        let id = reading.jump?.id
        reading.positions.cursors[today] = .init(minute: 640)
        reading.follow(yesterday)
        precondition(reading.selected == yesterday && reading.jump?.id == id && reading.expanded == [today])
        precondition(reading.positions.cursors[today]?.minute == 640)
        reading.open(yesterday)
        precondition(reading.jump?.id != id && reading.expanded == [today, yesterday])
        reading.collapse(today)
        precondition(reading.expanded == [yesterday])
        reading.open(today, focusClock: false)
        precondition(reading.positions.cursors[today]?.minute == 640 && reading.jump?.focusClock == false)
        reading.open(today)
        precondition(reading.positions.cursors[today] == nil)
        print("PASS continuous diary selection, no scroll feedback, empty dates, week and year boundaries")
    }

    private static func reviewSelection() throws {
        typealias Row = DiaryBrowser.Line
        typealias Change = CaptureBrowseCatalog.DiaryAddition
        func row(_ source: String, _ text: String, _ time: String = "09:02") -> Row {
            .init(id: UUID(), time: time, section: "工作", sentence: text, sources: [source], supplemental: false)
        }
        let chat = row("飞书", "和团队确认青竹试点的门店范围。", "09:00")
        let note = row("笔记", "记下笔记「我觉得青竹试点的关键在体验」")
        let task = row("新建任务", "新建任务「整理青竹试点报价」")
        let link = row("收藏", "收藏「青竹试点文档」")
        let shot = row("收藏", "收藏「截图 · 2026年12月30日 17:39」")
        let walk = row("手表录音", "用手表记录「沿湖走了一小段，雾还没散。」")
        let duplicate = row("笔记", "记下笔记「沿湖走了一小段，雾还没散」", "09:03")
        let routine = row("已完成任务", "完成任务「取快递」")
        let success = row("已完成任务", "完成任务「发布第一版」")
        let later = row("收藏", "收藏「青竹试点报价」", "19:30")
        let untimed = row("收藏", "收藏「青竹试点报价」", "上午")
        let raw = [chat, note, task, link, shot, walk, duplicate, routine, success, later, untimed]
        let day = "2026-12-30"
        for lines in [raw, Array(raw.reversed())] {
            let journey = DiaryJourney(lines: lines, foldChats: false)
            let story = DiaryStory(journey, independent: true)
            let anchors = story.groups.values.flatMap { $0 }
            let references = anchors.first { $0.id == chat.id }!.references
            precondition(Set(anchors.map(\.id)) == Set([chat.id, walk.id, success.id]))
            precondition(Set(references.map(\.id)) == Set([note.id, task.id, link.id]))
            precondition(anchors.first { $0.id == chat.id }?.referenceLabel == "相关 · 笔记、任务、收藏")
            precondition(story.ideas == [note])
            let accounted = anchors.flatMap(\.members) + references + story.tucked
            precondition(accounted.count == raw.count && Set(accounted.map(\.id)) == Set(lines.map(\.id)))
            let dial = DiaryDayIndex(journey, story: story, photos: [])
            precondition(Set(dial.points.map(\.id)) == Set(anchors.map(\.id)))
        }
        let rival = row("微信", "另一场青竹试点复盘。", "09:00")
        let ambiguous = DiaryStory(DiaryJourney(lines: [chat, rival, link], foldChats: false), independent: true)
        precondition(ambiguous.tucked == [link])
        let changes: [Change] = [.presentation(day: day, id: shot.id, mode: .show),
                                 .presentation(day: day, id: note.id, mode: .hide)]
        let decoded = try JSONDecoder().decode([Change].self, from: JSONEncoder().encode(changes))
        let visible = Change.applying(decoded, to: [day:raw])[day]!
        precondition(visible.map(\.sentence) == raw.map(\.sentence))
        let manual = DiaryStory(DiaryJourney(lines: visible, foldChats: false), independent: true)
        precondition(manual.ideas.isEmpty && !manual.tucked.contains { $0.id == shot.id })
        let cleared = Change.applying([.presentation(day: day, id: shot.id, mode: .automatic)], to: [day:visible])[day]!
        precondition(DiaryStory(DiaryJourney(lines: cleared, foldChats: false), independent: true).tucked.contains { $0.id == shot.id })
        print("PASS review selection, direct links, ambiguity, preserved originals, clock and synced choices")
    }

    static func main() async throws {
        continuousDiary()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = "2025-04-15"
        let date = DiaryBrowser.date(day)!
        try await calendarSync(day: day, date: date, dir: dir)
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
            let preview = try await store.previewCaptures(on: date, enabled: Set(DiaryActivity.allCases))
            precondition(store.days[day] == nil && JournalDocumentStore(directory: dir).days[day] == nil)
            let onlyNote = try await store.previewCaptures(on: date, enabled: [.note])
            precondition(onlyNote.count == 1 && onlyNote.first?.text == "记下笔记「散步」")
            try await store.importLocalTimeline(day: day)
            let first = store.days[day]!
            precondition(first.items == preview)
            precondition(first.items.map(\.timeLabel) == ["00:00", "08:00", "09:00", "12:00"])
            precondition(first.items[1].text == "用手表记录「散步」" && first.items.last?.text.contains("交付文档") == true)
            precondition(first.items.last?.section == .work && first.items[1].section == .life)
            let sourceID = first.items[1].evidence[0].source.rawValue
            precondition(sourceID == "手表录音" && DiaryBrowser.sourceLabel("随手记") == "括号清单")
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
            let safePreview = try await loaded.previewCaptures(on: date, enabled: Set(DiaryActivity.allCases))
            precondition(safePreview == updated.items)
            print("通过：首次预览不写入或重复显示，保留编辑和删除，排除待确认项。")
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
        do {
            var journal = JournalDay()
            journal.addCalendarPlans([appointment], day: day)
            for activity in [DiaryActivity.createdTask, .note, .bookmark, .ambient] {
                let body = "交付文档"
                let source = JournalEvidence(source: .init(rawValue: activity.rawValue), title: body, text: body, links: [])
                journal.items.append(JournalItem(section: .work, text: body, evidence: [source], minuteOfDay: 718))
                precondition(journal.timelineItems.count == journal.items.count)
                journal.items.removeLast()
            }
        }
        var repeatTitle = merged
        let later = JournalCalendarPlan(title: "交付文档", start: date.addingTimeInterval(16 * 3600), allDay: false, work: true)
        repeatTitle.addCalendarPlans([later], day: day)
        let keys = repeatTitle.items.flatMap(\.evidence).filter { $0.title == "交付文档" }.map(\.key)
        precondition(keys.count == 2 && Set(keys).count == 2)
        let removalDir = dir.appendingPathComponent("single-removal")
        let removalStore = JournalDocumentStore(directory: removalDir)
        removalStore.update(day) { $0 = repeatTitle }
        let matchedID = merged.timelineItems.first { $0.text == "完成任务「交付文档」" }!.id
        let preference = CaptureBrowseCatalog.DiaryAddition.presentation(day: day, id: matchedID, mode: .hide)
        precondition(removalStore.setDisplay(preference.display!, day: day, receipt: preference.id))
        let unchanged = JournalDocumentStore(directory: removalDir).days[day]!
        precondition(unchanged.timelineItems == repeatTitle.timelineItems && unchanged.manuallyEdited == repeatTitle.manuallyEdited)
        precondition(unchanged.displayChoices?[matchedID]?.mode == .hide && unchanged.acceptedMobileEntries?.contains(preference.id) == true)
        precondition(removalStore.setDisplay(.init(target: matchedID, mode: .show, changed: .now.addingTimeInterval(10)), day: day))
        precondition(removalStore.setDisplay(preference.display!, day: day, receipt: UUID()))
        precondition(removalStore.days[day]?.displayChoices?[matchedID]?.mode == .show)
        precondition(removalStore.removeEntry(matchedID, day: day))
        removalStore.update(day) { $0.addCalendarPlans(plans + [later], day: day, replacing: true) }
        let reloadedPage = JournalDocumentStore(directory: removalDir).days[day]!
        precondition(reloadedPage.timelineItems.count == repeatTitle.timelineItems.count - 1)
        precondition(reloadedPage.timelineItems.contains { $0.minuteOfDay == 960 && $0.sentence.contains("交付文档") })
        precondition(reloadedPage.removedIDs?.contains(DiaryBrowser.Line.plannedID(DiaryBrowser.Line.calendarKey(
            day: day, minute: 720, title: "交付文档"))) == true)
        precondition(reloadedPage.manuallyEdited == repeatTitle.manuallyEdited)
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
        do {
            let folder = dir.appendingPathComponent("edited-visits")
            let edited = JournalDocumentStore(directory: folder)
            let original = JournalItem(section: .life, text: "自己写的日记")
            edited.edit(day) { $0.items.append(original) }
            func deliver(_ store: JournalDocumentStore) {
                precondition(store.acceptMobileEntry(stop.id, day: day, section: stop.section,
                    minute: stop.minute, text: stop.sentence, source: stop.source, visit: stop.visit))
            }
            deliver(edited)
            deliver(edited)
            let saved = JournalDocumentStore(directory: folder)
            let page = saved.days[day]!
            precondition(page.items.count == 2 && page.items.first == original && page.pending.isEmpty)
            precondition(page.items.last?.id == stop.id && page.items.last?.visit == stop.visit)
            precondition(saved.removeEntry(stop.id, day: day))
            deliver(saved)
            precondition(saved.days[day]?.items == [original])
        }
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
        let channelHit = DiaryBrowser.Line(id: UUID(), time: "09:00", section: "工作", sentence: "张总明确了渠道成本", sources: ["微信"], supplemental: false)
        let offlineHits = DiarySearchHit.find(terms: ["全天记录", "报价"], days: [:], pending: clips)
        precondition(offlineHits.count == 1 && offlineHits.first?.line.id == suggestion.id)
        let pages = [suggestion.day: [channelHit, suggestion.line]]
        precondition(DiarySearchHit.find(terms: ["渠道", "报价"], days: pages).isEmpty)
        precondition(DiarySearchHit.find(terms: ["报价"], days: pages, pending: clips).count == 1)
        precondition(DiarySearchHit.find(terms: ["张总", "渠道", "微信"], days: pages).first?.line.id == channelHit.id)
        print("PASS diary search: same-entry terms, channel, pending offline excerpts, sync dedup")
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
        let operation = CaptureBrowseCatalog.DiaryAddition.removal(day: day, id: suggestion.id)
        let data = try JSONEncoder().encode(operation)
        let decoded = try JSONDecoder().decode(CaptureBrowseCatalog.DiaryAddition.self, from: data)
        precondition(decoded == operation && decoded.sentence.isEmpty && decoded.id != suggestion.id)
        let changes = [decoded, suggestion, operation]
        let visible = CaptureBrowseCatalog.DiaryAddition.applying(changes, to: pages)
        precondition(visible[day] == [channelHit])
        precondition(DiarySearchHit.find(terms: ["报价"], days: pages, pending: changes).isEmpty)
        for _ in 0..<2 {
            precondition(reopened.removeEntry(suggestion.id, day: day, receipt: operation.id))
        }
        let restored = JournalDocumentStore(directory: dir.appendingPathComponent("mixed"))
        precondition(restored.days[day]?.acceptedMobileEntries?.contains(operation.id) == true)
        precondition(restored.days[day]?.items.count == after.items.count - 1)
        precondition(restored.days[day]?.items.contains(where: { $0.id == stop.id }) == true)
        precondition(removalStore.removeEntry(suggestion.id, day: day, receipt: operation.id))
        precondition(removalStore.acceptMobileEntry(suggestion.id, day: day, section: suggestion.section,
            minute: suggestion.minute, text: suggestion.sentence, source: suggestion.source))
        precondition(removalStore.days[day]?.items.contains(where: { $0.id == suggestion.id }) == false)
        precondition(removalStore.days[day]?.pending.contains(where: { $0.id == suggestion.id }) == false)
        let one = DiaryPhoto(id: "one", minute: 435)
        let two = DiaryPhoto(id: "two", minute: 435)
        precondition(one.removalID != two.removalID && one.removalID == DiaryPhoto(id: "one", minute: 436).removalID)
        print("通过：单条删除、离线重发、日历重载和同分钟照片独立标识。")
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
        let chatScope = DiarySourceFilter("聊天"), recordsScope = DiarySourceFilter("主动记录")
        let otherScope = DiarySourceFilter("其他来源"), exact = DiarySourceFilter("微信")
        precondition(chatScope.specific == nil && chatScope.accepts(["微信"]) && chatScope.accepts(["飞书"]))
        precondition(!chatScope.accepts(["飞书日历"]) && !chatScope.accepts([]))
        precondition(recordsScope.accepts([]) && recordsScope.accepts(["随手记"]) && recordsScope.accepts(["手表录音"]))
        precondition(!recordsScope.accepts(voice.sources) && otherScope.accepts(voice.sources))
        precondition(otherScope.accepts(plan.sources) && !otherScope.accepts([]))
        precondition(exact.specific == "微信" && exact.accepts(["飞书", "微信"]) && !exact.accepts(["飞书"]))
        precondition(DiarySourceFilter(DiaryBrowser.manual).accepts([]) && !DiarySourceFilter("笔记").accepts([]))
        for activity in DiaryActivity.allCases {
            let id = activity.rawValue
            precondition(DiarySourceFilter("").accepts([id]) && DiarySourceFilter(id).accepts([id]))
            precondition([chatScope, recordsScope, otherScope].filter { $0.accepts([id]) }.count == 1)
        }
        func item(_ time: String?, _ source: String, _ text: String) -> Line {
            Line(id: UUID(), time: time, section: "工作", sentence: text, sources: [source], supplemental: false)
        }
        do {
            let early = item("10:00", "飞书日历", "日历安排「青竹试点评审」")
            let sameTime = item("10:00", "苹果日历", "日历安排「清泉沟通会」")
            let later = item("11:00", "苹果日历", "日历安排「看展」")
            let fact = item("09:59", "全天记录", "和团队讨论了青竹试点评审的结果。")
            let untimed = item(nil, "飞书日历", "日历安排「整个工作日」")
            let day = DiaryJourney(lines: [early, sameTime, later, fact, untimed], foldChats: false)
            let index = DiaryDayIndex(day, story: DiaryStory(day, independent: true), photos: [])
            let before = index.timeline(until: 599)
            precondition(before.upcoming.count == 3 && before.upcoming.last?.id == later.id)
            precondition(Set(before.upcoming.prefix(2).map(\.id)) == [early.id, sameTime.id])
            precondition(before.history.map(\.id) == [fact.id, untimed.id])
            let after = index.timeline(until: 600)
            precondition(after.upcoming.map(\.id) == [later.id])
            precondition(after.history.first(where: { $0.id == fact.id })?.linkedPlan == early)
            precondition(Set(after.history.map(\.id)) == [fact.id, sameTime.id, untimed.id])
            precondition(index.timeline(until: 1439).upcoming.isEmpty && index.pages.count == 5)
            let second = item("10:02", "微信", "收到了青竹试点评审的结果。")
            let duplicate = item("10:03", "苹果日历", "日历安排「青竹试点评审」")
            for rows in [[fact, early, second], [early, fact, duplicate]] {
                let ambiguous = DiaryJourney(lines: rows, foldChats: false)
                let view = DiaryDayIndex(ambiguous, story: DiaryStory(ambiguous, independent: true), photos: [])
                let history = view.timeline(until: 605).history
                precondition(history.count == 3 && history.allSatisfy { $0.linkedPlan == nil })
            }
            var crossing = DiaryCrossing()
            precondition(!crossing.tick("a", at: 0))
            crossing.begin("a")
            precondition(!crossing.tick("a", at: 1) && crossing.tick("b", at: 1.1))
            precondition(!crossing.tick("c", at: 1.2))
            crossing.begin("b")
            precondition(!crossing.tick("a", at: 1.3))
            crossing.begin("a")
            crossing.end()
            precondition(!crossing.tick("b", at: 3))
            crossing.begin("a")
            precondition(crossing.tick("b", at: 4))
        }
        let brief = item("10:01", "苹果日历", "青竹试点周会")
        let flight = item("10:01", "飞书日历", "青竹试点周会")
        let scheduled = DiaryJourney(lines: [decoded, flight])
        let scheduledMoments = DiaryStory(scheduled).moments(in: scheduled, photos: [.init(id: "same", minute: 610)])
        precondition(scheduledMoments.count == 3 && scheduledMoments[1].place == "花园" && scheduledMoments[2].place == "花园")
        precondition(scheduledMoments.map(\.markerSymbol) == ["mappin.and.ellipse", "calendar", "photo"])
        precondition(DiaryMarker.symbol(for: ["苹果日历"]) == "calendar")
        precondition(DiaryMarker.symbol(for: ["飞书", "微信"]) == "bubble.left.and.bubble.right")
        precondition(DiaryMarker.symbol(for: ["全天记录", "飞书日历"]) == "waveform")
        precondition(DiaryMarker.symbol(for: ["手表录音"]) == "applewatch")
        precondition(DiaryMarker.symbol(for: []) == "square.and.pencil")
        precondition(scheduled.chats.isEmpty && scheduledMoments[1].event?.provenance == "1 条日程")
        let first = item("10:03", "全天记录", "讨论了青竹试点的报价")
        let nearby = item("10:05", "全天记录", "打算先挑两家门店做验证")
        let following = item("10:09", "全天记录", "先不扩大范围")
        let later = item("10:16", "全天记录", "准备出门了")
        let sample = [decoded, first, nearby, following, later, chat]
        let visits = DiaryJourney(lines: sample)
        let groups = DiaryStory(visits).groups[decoded.id]!
        precondition(groups.count == 2 && groups[0].recordingInterval == "10:03 – 10:09")
        precondition(groups[0].byTime && groups[0].summary == first.sentence)
        precondition(groups[0].originals == [first, nearby, following])
        precondition(groups[1].originals == [later])
        precondition(DiaryDigest.input(visits.summaryLines) == [first, nearby, following, later, chat].map(\.sentence))
        for original in [[first, nearby], [decoded, first, unknown],
                         [decoded, voice, item("10:01", "手表录音", "随手记下"), nearby]] {
            let runs = DiaryStory(DiaryJourney(lines: original)).groups.values.flatMap { $0 }
            precondition(runs.allSatisfy { $0.recordingInterval == nil })
        }
        let interrupted = item("10:04", "飞书日历", "例行同步")
        let apart = DiaryJourney(lines: [decoded, first, interrupted, nearby])
        precondition(DiaryStory(apart).groups.values.flatMap { $0 }.count == 3)
        let many = (0..<18).map { item(String(format: "10:%02d", $0), "全天记录", "录音片段 \($0)") }
        let bounded = DiaryStory(DiaryJourney(lines: [decoded] + many)).groups[decoded.id]!
        precondition(bounded.allSatisfy { $0.clips.count <= 8 } && bounded.flatMap(\.members) == many)
        let unbundled = DiaryStory(DiaryJourney(lines: sample, foldChats: false))
        precondition(unbundled.groups.values.flatMap { $0 }.allSatisfy { $0.originals.count == 1 })
        print("PASS bounded ambient groups, visit and calendar boundaries, original identity and unfiltered summary")
        let combinedFlight = DiaryStory(DiaryJourney(lines: [decoded, flight, first]))
        precondition(combinedFlight.groups.values.flatMap { $0 }.first?.originals.map(\.id) == [flight.id, first.id])
        let second = item("10:24", "全天记录", "青竹试点决定先在两家门店上线")
        let note = item("10:25", "手表录音", "用手表记录「我觉得青竹试点的关键是效果」")
        let other = item("10:25", "笔记", "记下笔记「明天去买花」")
        let bookmark = item("10:26", "收藏", "收藏「青竹试点文档」")
        let todo = item("10:27", "新建任务", "新建任务「发送青竹试点报价」")
        let message = item("10:28", "微信", "青竹试点的报价已确认")
        let vagueChat = item("上午", "飞书", "青竹试点")
        let late = item("18:32", "飞书", "青竹试点")
        let input = [decoded, brief, first, second, note, other, bookmark, todo, message, vagueChat, late]
        let story = DiaryStory(DiaryJourney(lines: input))
        let events = story.groups.values.flatMap { $0 }
        let joined = events.first { $0.id == first.id }!
        precondition(joined.originals.map(\.id) == [brief,first,second,note,bookmark,todo,message].map(\.id))
        precondition(events.count == 2 && story.ideas.map(\.id) == [note.id])
        precondition(DiaryStory(DiaryJourney(lines: input.reversed())).groups.values.flatMap { $0 }.first { $0.id == first.id }?.originals == joined.originals)
        let revision = Line(id: note.id, time: note.time, section: note.section, sentence: "改到下周", sources: note.sources, supplemental: false)
        let editing = DiaryStory(DiaryJourney(lines: [first, revision]), matchingLines: [note.id: note])
        precondition(editing.groups[first.id]?.first?.originals.last?.sentence == revision.sentence)
        precondition(editing.groups[first.id]?.count == 1)
        let filtered = DiaryStory(DiaryJourney(lines: input, foldChats: false))
        precondition(filtered.groups.values.flatMap { $0 }.allSatisfy { $0.originals.count == 1 })
        precondition(DiaryPhoto(id: "start", minute: 600).stopID(in: mixed.stops) == decoded.id)
        precondition(DiaryPhoto(id: "overlap", minute: 661).stopID(in: mixed.stops) == nil)
        precondition(DiaryPhoto(id: "end", minute: 690).stopID(in: journey.stops) == nil)
        precondition(DiaryPhoto(id: "night", minute: 10).stopID(in: afterMidnight.stops) == stop.id)
        let walk = DiaryJourney(lines: input)
        let moments = story.moments(in: walk, photos: [.init(id: "a", minute: 610), .init(id: "b", minute: 612), .init(id: "c", minute: 696)])
        precondition(moments.map(\.time) == ["10:00", "10:03", "10:10", "10:25", "11:36"])
        precondition(moments[2].place == "花园" && moments[2].images.count == 2 && moments.last?.place == nil)
        precondition(moments.first?.recordings == 2 && moments[1].event?.originals.count == 7)
        let dial = DiaryDayIndex(walk, story: story, photos: [.init(id: "a", minute: 610), .init(id: "b", minute: 612)])
        precondition(dial.points.count == input.count - 1 + 2)
        precondition(Set(dial.points.map(\.id)).count == dial.points.count)
        precondition(dial.points.map(\.minute) == dial.points.map(\.minute).sorted())
        precondition(dial.points.filter { $0.minute == 625 }.count == 2)
        precondition(dial.point(at: 625, preferred: note.id)?.id == note.id)
        precondition(dial.point(at: 625, preferred: other.id)?.id == other.id)
        precondition(dial.point(at: 624, preferred: other.id)?.id == second.id)
        precondition(dial.point(at: 624, preferred: nil)?.page == first.id)
        precondition(dial.point(at: 627, preferred: nil)?.id == todo.id)
        precondition(dial.latest(until: 628)?.id == message.id)
        precondition(dial.latest(until: 1112)?.id == late.id)
        precondition(!dial.points.contains { $0.id == vagueChat.id })
        precondition(dial.point(at: 611, preferred: nil)?.photo?.id == "a")
        precondition(dial.point(at: 612, preferred: nil)?.photo?.id == "b")
        precondition(dial.place(at: 600) == "花园" && dial.place(at: 690) == nil)
        let all = DiaryJourney(lines: input, foldChats: false)
        let timeline = DiaryDayIndex(all, story: DiaryStory(all, independent: true), photos: [
            .init(id: "photo", minute: 610), .init(id: "private", minute: 720, screenshot: true)])
        let items = timeline.timeline(until: 630).history
        precondition(items.first?.time == "10:28" && items.contains { $0.id == message.id })
        precondition(!items.contains { $0.id == todo.id || $0.id == bookmark.id })
        precondition(!timeline.points.map(\.id).contains(todo.id))
        try reviewSelection()
        let reel = DiaryReel(timeline, until: 630)
        precondition(!reel.manual && reel.scenes.allSatisfy { $0.point.minute <= 630 })
        precondition(reel.narratable.allSatisfy { $0.point.line?.visit == nil && $0.point.photo == nil && !$0.point.plan })
        let briefResponse = try reel.narration(#"{"lines":[]}"#)
        precondition(briefResponse.isEmpty)
        let response = try JSONEncoder().encode(["lines": reel.narratable.map { _ in "一段真实的文字。" }])
        let captions = try reel.narration(String(decoding: response, as: UTF8.self))
        precondition(!captions.isEmpty && Set(captions.keys) == Set(reel.narratable.map(\.id)))
        precondition(reel.scenes.contains { $0.image?.id == "photo" })
        precondition(reel.frame(-1)?.visit?.place == "花园")
        precondition(reel.frame(reel.end)?.position == reel.scenes.count - 1)
        let samples = stride(from: 0.0, through: reel.end, by: 0.1)
        let minutes = samples.compactMap { reel.frame($0)?.minute }
        precondition(minutes == minutes.sorted())
        for x in stride(from: 0.0, through: 1.0, by: 0.005) {
            let frame = reel.scrub(x)
            precondition(frame.minute == min(630, Int((x * 1440).rounded())))
            precondition(abs(frame.progress - min(630.0 / 1440, x)) <= 0.5 / 1440)
        }
        precondition(minutes == samples.reversed().compactMap { reel.frame($0)?.minute }.reversed())
        precondition(DiaryReel(timeline, until: 540).frame(0) == nil)
        let carried = DiaryJourney(lines: [], carry: carry)
        let overnight = DiaryDayIndex(carried, story: DiaryStory(carried), photos: [.init(id: "morning", minute: 30)])
        let continuous = DiaryReel(overnight, until: 1439, day: next)
        precondition(continuous.browse(30).visit?.id == stop.id && continuous.browse(30).scene?.image?.id == "morning")
        precondition(continuous.browse(60).visit == nil)
        let quiet = DiaryJourney(lines: [line("10:26"), line("18:58")], foldChats: false)
        let index = DiaryDayIndex(quiet, story: DiaryStory(quiet), photos: [
            .init(id: "swim1", minute: 976), .init(id: "swim2", minute: 993)
        ])
        let movie = DiaryReel(index, until: 1439)
        precondition(movie.scrub(0).minute == 0 && movie.scrub(1).minute == 1439)
        precondition(movie.scrub(0.5).minute == 720 && movie.scrub(0.5).scene == nil)
        precondition(movie.browse(472).scene == nil && movie.browse(626).scene?.point.minute == 626)
        precondition(movie.browse(984).scene?.image?.id == "swim1")
        precondition(movie.browse(985).scene?.image?.id == "swim2")
        precondition(movie.browse(1079).scene == nil && movie.browse(1137).scene == nil)
        precondition(movie.browse(1138).scene?.point.minute == 1138)
        for m in 0..<1440 {
            let sample = movie.scrub(Double(m) / 1440)
            precondition(sample.minute == m)
            if let scene = sample.scene {
                if let photo = scene.image { precondition(abs(photo.minute - m) <= 10) }
                else { precondition((0...5).contains(m - scene.point.minute)) }
            }
        }
        print("PASS 1440 real minutes, quiet intervals, nearest photograph and overnight photo-only day")
        try checkDiaryWeather()
        precondition(!DiaryReel(timeline, until: 1439).scenes.contains { $0.image?.screenshot == true })
        let review = DiaryReel(timeline, until: 1439, start: first.id)
        precondition(review.manual && review.scenes[review.initial].id == first.id)
        precondition(review.scenes.count == timeline.points.count)
        let mixedMedia = DiaryDayIndex(all, story: DiaryStory(all, independent: true), photos: [
            .init(id: "garden", minute: 604), .init(id: "late", minute: 1113)
        ])
        let scenes = DiaryReel(mixedMedia, until: 1439).scenes
        precondition(scenes.contains { $0.id == first.id && $0.image?.id == "garden" })
        precondition(scenes.allSatisfy { $0.id != late.id || $0.image == nil })
        precondition(DiaryReel(mixedMedia, until: 603).scenes.allSatisfy { $0.image == nil })
        let night = DiaryDayIndex(afterMidnight, story: DiaryStory(afterMidnight), photos: [])
        daylight()
        precondition(night.pageLights.first == .midnight && night.pageLights.count == night.pages.count)
        precondition(dial.pageLights[2] == DiaryLight.at(610))
        precondition(night.points.count == 2 && night.place(at: 10) == stop.line.visit?.place)
        precondition(night.position(at: 29) == nil && night.position(at: 30) == 0)
        precondition(DiaryDayIndex(mixed, story: DiaryStory(mixed), photos: []).place(at: 661) == nil)
        let morning = item("08:00", "笔记", "出发前看了一眼地图")
        let lateNotes = DiaryJourney(lines: [morning, item("晚上", "笔记", "翻完上一本书。"), item(nil, "笔记", "未标明时间")])
        let uncertain = DiaryDayIndex(lateNotes, story: DiaryStory(lateNotes), photos: [])
        precondition(uncertain.points.count == 1)
        precondition(uncertain.pageLights.map(\.night) == [false, true, true])
        let parts = uncertain.pages.compactMap(DiaryLandmark.init)
        precondition(parts.map(\.period) == ["清晨", "晚上"])
        precondition(parts.last?.title == "晚上" && parts.first?.id == morning.id)
        precondition(night.pages.first.flatMap(DiaryLandmark.init) == nil)
        precondition(uncertain.pages.last?.time == nil)
        let source = DiaryJourney(lines: [plan, morning, vague, unknown, flight])
        let clock = DiaryDayIndex(source, story: DiaryStory(source), photos: [])
        precondition(clock.latest(until: 479) == nil && clock.latest(until: 1439)?.id == morning.id)
        precondition(clock.point(at: 640, preferred: plan.id)?.plan == true)
        precondition(clock.neighbor(from: 480, preferred: morning.id, direction: -1) == nil)
        precondition(clock.neighbor(from: 480, preferred: morning.id, direction: 1)?.plan == true)
        precondition(dial.inChat(dial.latest(until: 1112)!))
        precondition(!dial.inChat(dial.latest(until: 628)!))
        let full = DiaryDayIndex.Scale.day
        precondition(full.minute(at: -0.1) == 0 && full.minute(at: 1.1) == 1439)
        precondition(DiaryDayIndex.clock(full.minute(at: 0.5)) == "12:00")
        for minute in 0..<1440 {
            let x = full.fraction(minute)
            precondition(full.minute(at: x) == minute)
            for width in [254.0, 325.0, 671.0] {
                let detail = DiaryDayIndex.Scale.detail(at: x, width: width)
                precondition(detail.minute(at: x) == minute)
                precondition(detail.minute(at: 0) >= 0 && detail.minute(at: 1) < 1440)
                precondition(detail.minute(at: 0.5 + 1.0 / Double(detail.span)) == detail.minute(at: 0.5) + 1)
            }
            precondition(dial.point(at: minute, preferred: nil)?.id == dial.points.last { $0.minute <= minute }?.id)
        }
        print("PASS diary clock, simultaneous entries, photo groups, folded chat, plan boundaries and all 1,440 minutes")
        print("通过：跨来源归并、原文不丢失、筛选、想法提取、照片时段关联。")
        print("通过：三视图、地点元数据往返、旧版停留、交叠与跨日、计划和时段不推断位置。")
    }
    private static func checkDiaryWeather() throws {
        func stop(_ time: String, _ lat: Int?, _ minutes: Int) -> DiaryJourney.Stop {
            let cell = lat.map { CaptureBrowseCatalog.DiaryVisit.Cell(latitudeHundredths: $0, longitudeHundredths: 10406) }
            return DiaryJourney.Stop(.init(id: UUID(), time: time, section: "生活", sentence: "停留",
                sources: ["地点停留"], supplemental: false, visit: .init(place: "河畔", minutes: minutes, cell: cell)))!
        }
        let a = stop("07:00", 3066, 180), b = stop("10:00", 3025, 90)
        let route = DiaryWeather.Route("2026-12-31", [a,b])
        precondition(route.primary == a && route.visit(599) == a && route.visit(600) == b && route.visit(690) == nil)
        precondition(route.query(a) != route.query(b) && route.query(stop("07:00", nil, 90)) == nil)
        precondition(route.query(stop("07:00", 9200, 90)) == nil)
        precondition(DiaryWeather.Route("2018-01-01", [a]).query(a) == nil)
        precondition(DiaryWeather.Route(route.day, [a,stop("09:00", 3025, 60)]).visit(550) == nil)
        func time(_ m: Int) -> Date { route.instant(m)! }
        let hours = [4,7,8,9,12,17,21].map { h in
            DiaryWeather.Hour(date: time(h * 60), degrees: 6, condition: h == 8 ? .rain : .clear,
                              cloud: 0.2, daylight: (7...17).contains(h))
        }
        let weather = DiaryWeather(days: [.init(date: time(0), dawn: time(450), dusk: time(1050),
                                                  low: 3, high: 14, condition: .mostlyClear)], hours: hours, credit: nil)
        precondition(weather.sky(at: time(479))?.rain == false && weather.sky(at: time(480))?.rain == true)
        precondition(weather.sky(at: time(600)) == nil)
        precondition(weather.sky(at: time(450))?.lightMinute == 355)
        precondition(weather.sky(at: time(1050))?.lightMinute == 1080)
        precondition(weather.summary(stop: a, route: route)?.contains("8 时转雨") == true)
        let remote = DiaryWeather(days: [.init(date: time(0), dawn: time(1220), dusk: time(338),
                                                 low: 2, high: 8, condition: .clear)], hours: hours, credit: nil)
        precondition(remote.sky(at: time(270))!.lightMinute < 1080 && remote.sky(at: time(270))!.lightMinute > 355)
        precondition(remote.sky(at: time(720))!.lightMinute < 310 || remote.sky(at: time(720))!.lightMinute > 1120)
        precondition(remote.sky(at: time(1260))!.lightMinute > 355 && remote.sky(at: time(1260))!.lightMinute < 1080)
        print("PASS weather route, missing hours, ambiguous stops, rain change, cross-midnight sun")
    }
}
