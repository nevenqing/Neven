import SwiftUI
import WebKit

// The simulator harness runs from a unique, unsigned test bundle with no app groups,
// cloud session, incoming shares, voice capture, or App Intents enabled.
@main @MainActor
struct PhoneInboxSnapshots: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    static let scene = ProcessInfo.processInfo.environment["SNAPSHOT_SCENE"] ?? "today"
    static let dark = ProcessInfo.processInfo.environment["SNAPSHOT_STYLE"] == "dark"
    static let documents = URL.documentsDirectory

    // Let the simulator recorder start after the list settles. Never open the microphone.
    static func waitForDemo() async -> Bool {
        let marker = documents.appendingPathComponent("demo.play")
        for _ in 0..<2500 {
            guard !Task.isCancelled else { return false }
            if FileManager.default.fileExists(atPath: marker.path) { return true }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return false
    }

    static func finishDemo() {
        try! Data().write(to: documents.appendingPathComponent("demo.done"), options: .atomic)
    }

    private let store: CaptureStore
    private let sync: CaptureFolderSync
    private let watch: PhoneWatchVoiceInbox
    @State private var showingBackTapGuide = false
    @State private var keyboardWasShown = false
    @State private var keyboardWasDismissed = false

    private static func verifyPress() {
        let origin = ContinuousClock.now
        func outcome(after milliseconds: Int, travel: CGFloat = 1) -> PhoneCapturePress.Outcome {
            var press = PhoneCapturePress()
            press.track(distance: 0, now: origin)
            press.track(distance: travel, now: origin + .milliseconds(50))
            let result = press.finish(distance: 0, now: origin + .milliseconds(milliseconds))
            precondition(press.finish(distance: 0, now: origin + .seconds(2)) == .cancel)
            return result
        }
        precondition(PhoneCapturePress.cueTime == .milliseconds(100))
        precondition(PhoneCapturePress.holdTime == .milliseconds(300))
        precondition(outcome(after: 85) == .create)
        precondition(outcome(after: 100) == .create)
        precondition(outcome(after: 150) == .create)
        precondition(outcome(after: 279) == .create)
        precondition(outcome(after: 280) == .cancel)
        precondition(outcome(after: 299) == .cancel)
        precondition(outcome(after: 300) == .voice)
        precondition(outcome(after: 320) == .voice)
        precondition(outcome(after: 300, travel: 25) == .cancel)
        precondition(outcome(after: 450, travel: 28) == .cancel)
        precondition(outcome(after: 90, travel: 28) == .cancel)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: 0, height: 0)) == .lift)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: -8, height: 2)) == .lift)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: 90, height: 0)) == .lift)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: -70, height: -130)) == .edit)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: -100, height: -20)) == .cancel)
        precondition(PhoneVoiceRelease.gesture(CGSize(width: -16, height: -29)) == .lift)
        var delayed = PhoneCapturePress()
        let touch = Date()
        delayed.track(distance: 0, eventTime: touch, now: origin)
        precondition(delayed.finish(distance: 0, eventTime: touch.addingTimeInterval(0.05),
                                    now: origin + .milliseconds(450)) == .create)
    }

    private static func verifyTodayIsland() {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 8, minute: 30, second: 0, of: Date())!
        let start = calendar.startOfDay(for: now)
        func sample(_ name: String, day: Int = 0, hour: Int = 0, completed: Bool = false) -> Capture {
            let date = calendar.date(byAdding: .day, value: day, to: start)!
            return Capture(id: UUID(), text: name, kind: .task, createdAt: now,
                           dueDate: calendar.date(byAdding: .hour, value: hour, to: date),
                           completed: completed, updatedAt: now, dueDateIsManual: true,
                           manualPrecision: hour == 0 ? .allDay : .time)
        }
        var archive = sample("归档")
        archive.archivedTaskStatus = .abandoned
        var note = sample("笔记")
        note.kind = .thought
        var undated = sample("没有日期")
        undated.dueDate = nil
        // Today and future share one color. Only a change of local day can turn a task red.
        let timed = sample("早会", hour: 8)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        for reference in [start.addingTimeInterval(-1), now, tomorrow.addingTimeInterval(-1)] {
            precondition(timed.deadlineColor(now: reference, calendar: calendar) == RecordTimeColor.scheduled)
        }
        precondition(timed.deadlineColor(now: tomorrow, calendar: calendar) == RecordTimeColor.overdue)
        for task in [archive, note, undated, sample("已完成", day: -1, completed: true)] {
            precondition(task.deadlineColor(now: tomorrow, calendar: calendar) == RecordTimeColor.metadata)
        }
        let excluded = [sample("明天", day: 1), archive, note, sample("已完成", completed: true), undated]
        precondition(TodayAttributes.snapshot(excluded, showTitles: true, now: now).count == 0)
        let records = excluded + [sample("已过期", day: -1), sample("全天"), sample("傍晚", hour: 18), sample("上午", hour: 9)]
        let state = TodayAttributes.snapshot(records, showTitles: true, now: now)
        precondition(state.count == 4 && state.items.map(\.title) == ["上午", "傍晚", "全天", "已过期"])
        precondition(state.items.last?.time == TodayAttributes.Item.overdueLabel)
        let hidden = TodayAttributes.snapshot(records, showTitles: false, now: now)
        precondition(hidden.count == 4 && hidden.items.isEmpty && hidden.current == nil)
        let long = Array(repeating: sample(String(repeating: "☕️整理", count: 90)), count: 20)
        let limited = TodayAttributes.snapshot(long, showTitles: true, now: now)
        let data = try! JSONEncoder().encode(limited)
        precondition(limited.count == 20 && limited.items.count == 6 && data.count < 3600)
        let urgent = TodayAttributes.snapshot(records + [sample("紧急回电"), sample("不紧急")], showTitles: true, now: now)
        precondition(urgent.items.prefix(2).map(\.title) == ["上午", "紧急回电"])
        precondition(!PhoneTodayActivity.canCountDown(now, now: now))
        precondition(PhoneTodayActivity.canCountDown(now.addingTimeInterval(600), now: now))
        precondition(!PhoneTodayActivity.canCountDown(now.addingTimeInterval(8 * 3600), now: now))
        for (category, filter, expected) in [
            (CaptureCategory.task, InboxSmartFilter.taskAll, "梳理任务"),
            (.task, .taskToday, "排优先级"), (.idea, .ideaUnsorted, "智能分类"),
            (.collection, .collectionAll, "提炼要点"), (.idea, .memoWeek, "回顾重点")
        ] {
            let request = ContextInsightRequest(title: "", category: category, filter: filter, records: [])
            precondition(request.previewLabel == expected)
        }

        // Exercise the same guarded writes as lock-screen actions without requesting a live activity.
        let file = Self.documents.appendingPathComponent(UUID().uuidString).appendingPathComponent("commands.json")
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = CaptureStore(fileURL: file)
        let task = store.add("校对", kindOverride: .task, inferDueDate: false,
                             fallbackDueDate: now.addingTimeInterval(1800), fallbackPrecision: .time,
                             taskRecurrence: .init(frequency: .daily))!
        let item = TodayAttributes.item(task, today: start)
        let restored = try! JSONDecoder().decode(TodayAttributes.Item.self, from: JSONEncoder().encode(item))
        precondition(!item.token.isEmpty && restored.token == item.token)
        try! PhoneTodayActivity.apply(.later, item: restored, store: store, now: now)
        let later = store.records.first(where: { $0.id == task.id })!
        precondition(later.dueDate == now.addingTimeInterval(2400) && later.taskRecurrence == task.taskRecurrence)
        precondition((try? PhoneTodayActivity.apply(.complete, item: item, store: store, now: now)) == nil)
        let current = TodayAttributes.item(later, today: start)
        try! PhoneTodayActivity.apply(.complete, item: current, store: store, now: now)
        precondition((try? PhoneTodayActivity.apply(.complete, item: current, store: store, now: now)) == nil)
        precondition(store.records.count == 2 && store.records.filter(\.completed).map(\.id) == [task.id])
        precondition(store.records.first(where: { $0.id != task.id })?.taskRecurrence == task.taskRecurrence)
    }

    private static func verifyListCache() {
        let calendar = Calendar.current
        let now = Date()
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        var first = Capture(id: UUID(), text: "走查", kind: .thought, createdAt: now, completed: false,
                            updatedAt: now, noteTitle: "走查", noteMarkdown: "# 走查\r\n\n- [ ] 检查布局\n后续内容")
        precondition(first.phoneListText.title == "走查" && first.phoneListText.summary == "检查布局")
        first.noteMarkdown = "| 项目 | 状态 |\n|---|---|\n| **输入** | 正常 |"
        precondition(first.phoneListText.summary == "输入 · 正常")
        first.noteMarkdown = "\n### 滴答清单迁移\n迁移信息"
        precondition(first.phoneListText.summary == nil)
        let link = Capture(id: UUID(), text: "https://example.com/guide", kind: .article, createdAt: now,
                           completed: false, updatedAt: now)
        precondition(link.phoneListText.title == "example.com" && link.phoneListText.summary == "/guide")
        let cache = PhoneListCache()
        let records = [first, link]
        func scope(_ page: PhonePage, day: Date, catalog: CaptureBrowseCatalog? = nil) -> PhoneBrowseScope {
            PhoneBrowseScope(page: page, catalog: catalog, selection: nil, now: day, calendar: calendar)
        }
        let notes = scope(.idea, day: now)
        precondition(cache.counts(records, revision: 1, scope: notes)["idea.today"] == 1)
        precondition(cache.counts(records, revision: 1, scope: scope(.collection, day: now))["collection.web"] == 1)
        var filtered = notes
        filtered.time = .ideaYesterday
        precondition(cache.counts(records, revision: 1, scope: filtered)["idea.today"] == 1)
        precondition(cache.counts(records, revision: 1, scope: scope(.idea, day: tomorrow))["idea.yesterday"] == 1)
        let catalog = CaptureBrowseCatalog(memberships: ["idea": [first.id.uuidString: "design"]])
        let assigned = scope(.idea, day: tomorrow, catalog: catalog)
        precondition(cache.counts(records, revision: 1, scope: assigned)["design"] == 1)
        precondition(cache.counts([link], revision: 2, scope: assigned).isEmpty)

        let task = Capture(id: UUID(), text: "回电", kind: .task, createdAt: now, completed: false, updatedAt: now)
        for (page, record) in [(PhonePage.idea, first), (.task, task), (.collection, link)] {
            let key = page.rawValue
            let group = InboxClassificationSection(id: key + ".topics", name: "工作", collapsed: true, items: [
                .init(id: "design", name: "设计"), .init(id: key + ".unsorted", name: "待分类")
            ])
            let catalog = CaptureBrowseCatalog(sections: [key: [group]]).unifiedNotes
            let unfiled = PhoneBrowseScope(page: page, catalog: catalog, selection: key + ".unsorted", now: now, calendar: calendar)
            let sections = unfiled.sections
            precondition(sections.first?.isOverview == true && sections[1].isUnfiledSection)
            let collapsed = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, false) })
            for selection in [unfiled.item?.id, "design", nil] {
                let visible = sections.filter { $0.expandedInDrawer(collapsed, selected: selection) }
                precondition(visible == [sections[1]] && visible.flatMap(\.items).map(\.id) == [key + ".unsorted"])
            }
            precondition(unfiled.insightRequest(records: [record], terms: [])?.mode == .organize)
            precondition(unfiled.title == "待分类" && unfiled.entryTarget.topicID == nil && unfiled.entryTarget.category == record.category)
            precondition(unfiled.counts(for: [record])[unfiled.item!.id] == nil)
            precondition(unfiled.matches(record, in: unfiled.item, dates: unfiled.dates))
            var filed = record
            filed.topicAssignment = .init(category: record.category, topicID: "design", changedAt: now)
            precondition(!unfiled.matches(filed, in: unfiled.item, dates: unfiled.dates))
            var topic = PhoneBrowseScope(page: page, catalog: catalog, selection: "design", now: now, calendar: calendar)
            precondition(topic.entryTarget.category == record.category && topic.entryTarget.topicID == "design")
            precondition(topic.matches(filed, in: topic.item, dates: topic.dates))
            if page == .task {
                var draftKeys: Set<String> = [topic.entryDraftKey]
                precondition(topic.entryDraftKey == topic.key)
                for filter in [InboxSmartFilter.taskTomorrow, .taskUndated] {
                    topic.time = filter
                    precondition(draftKeys.insert(topic.entryDraftKey).inserted)
                    let standalone = PhoneBrowseScope(page: page, catalog: catalog, selection: filter.rawValue, now: now, calendar: calendar)
                    let day = filter == .taskTomorrow ? calendar.startOfDay(for: tomorrow) : nil
                    precondition(topic.entryTarget == .init(category: .task, topicID: "design", fallbackDay: day, inferDate: filter != .taskUndated))
                    precondition(standalone.entryTarget == .init(category: .task, topicID: nil, fallbackDay: day, inferDate: filter != .taskUndated))
                }
            }
        }
    }

    init() {
        Self.verifyPress()
        Self.verifyTodayIsland()
        Self.verifyListCache()
        let prefs = UserDefaults.standard
        let scene = Self.scene
        // Only the nickname test explicitly relaunches with the previous profile.
        if ProcessInfo.processInfo.environment["FIXTURE_KEEP_PROFILE"] != "1" {
            prefs.removeObject(forKey: "phone.profile.v1")
        }
        prefs.removeObject(forKey: "recordsSync.folderName")
        prefs.set(scene == "backTapTested", forKey: BackTapGesture.trialKey)
        prefs.set(scene == "backTapTested", forKey: BackTapGesture.swapKey)
        if scene.hasPrefix("empty") { prefs.removeObject(forKey: FirstCaptureGuide.finishedKey) }
        prefs.set(scene != "tip" && scene != "emptyGuide", forKey: "phone.capture.holdHintSeen")
        let board = scene.hasPrefix("category")
        let page: CaptureCategory
        switch scene {
        case "notes", "emptyNote", "memo", "chat", "filing", "knowledge", "recap", "quickNote", "categoryNotes", "categoryFlow", "categoryDual":
            page = .idea
        case "collection", "bookmarkDetail", "emptyCollection", "quickCollection", "categoryCollections":
            page = .collection
        default:
            page = .task
        }
        prefs.set(page.rawValue, forKey: "phone.workspace.page")
        if scene == "journalTabs" {
            prefs.set("idea,collection,task,journal", forKey: "phone.workspace.moduleOrder")
        } else {
            prefs.removeObject(forKey: "phone.workspace.moduleOrder")
        }
        prefs.set("", forKey: "phone.workspace.detail")
        prefs.set("", forKey: "phone.workspace.memoEditor")
        prefs.removeObject(forKey: "phone.workspace.filters")
        for key in prefs.dictionaryRepresentation().keys where key.hasPrefix("browse.") {
            prefs.removeObject(forKey: key)
        }
        // Screenshots open directly on the board. Interaction tests also start
        // from categoryFlow, which exercises the actual view picker instead.
        switch scene {
        case "categoryNotes": prefs.set(true, forKey: "browse.notes.categories")
        case "categoryTasks": prefs.set(BrowseMode.categories.rawValue, forKey: "browse.tasks.layout")
        case "categoryCollections": prefs.set(true, forKey: "browse.collection.categories")
        default: break
        }
        let groups: [InboxClassificationSection] = [
            .init(id: "task.overview", name: "速览", items: InboxSmartFilter.allCases.filter { $0.category == .task }.map {
                .init(id: $0.rawValue, name: $0.title)
            }),
            .init(id: "task.topics", name: "我的分类", items: [
                .init(id: "work", name: "👨🏻‍💻 工作"),
                .init(id: "reading", name: "阅读清单"),
                .init(id: "life", name: "🦴 生活")
            ])
        ]
        var catalog = CaptureBrowseCatalog(sections: [
            "task": groups,
            "idea": [.init(id: "idea.topics", name: "主题", items: [.init(id: "design", name: "产品与设计")])]
        ])
        if board {
            catalog.sections["idea"]?[0].items.append(contentsOf: [
                .init(id: "outdoor", name: "户外旅行", appearance: .init(icon: "leaf", color: "green")),
                .init(id: "books", name: "阅读计划", appearance: .init(icon: "book", color: "indigo")),
                .init(id: "baking", name: "烘焙", appearance: .init(icon: "fork.knife", color: "orange"))
            ])
            catalog.sections["collection"] = [
                .init(id: "collection.topics", name: "收藏夹", items: [
                    .init(id: "places", name: "去过的地方", appearance: .init(icon: "airplane", color: "teal")),
                    .init(id: "inspiration", name: "灵感库", appearance: .init(icon: "lightbulb", color: "orange"))
                ])
            ]
        } else if scene == "filing" {
            catalog.sections["idea"]?[0].items.append(contentsOf: [
                .init(id: "outdoor", name: "户外旅行"), .init(id: "books", name: "阅读计划"),
                .init(id: "food", name: "美食烹饪"), .init(id: "other", name: "工作")
            ])
        }
        if scene.hasPrefix("journal") || scene == "tabDemo" || scene == "contextSearch" {
            if scene.hasPrefix("journal") { prefs.set("journal", forKey: "phone.workspace.page") }
            prefs.set("示例", forKey: "recordsSync.folderName")
            let topics = ["和团队敲定了下周的发布计划。", "修改了阅读清单的分组方式。", "整理了本周的客户访谈记录。", "讨论了手表录音的交互细节。", "试用了新的日历视图。"]
            catalog.diary = Dictionary(uniqueKeysWithValues: zip([-1,-2,-4,-11,-44], topics).map { offset, text in
                let day = DiaryBrowser.calendar.date(byAdding: .day, value: offset, to: .now)!
                var lines: [CaptureBrowseCatalog.DiaryLine] = [
                    .init(id: UUID(), time: "09:30", section: "工作", sentence: text, sources: ["飞书"], supplemental: false),
                    .init(id: UUID(), time: "下午", section: "工作", sentence: "收到试用反馈，确认两个需要调整的细节。", sources: ["微信"], supplemental: false),
                    .init(id: UUID(), time: "19:20", section: "生活", sentence: "晚饭后沿着河边散步。", sources: [], supplemental: false)
                ]
                if offset == -1 && ["journalDetail", "journalLarge", "journalChat", "journalRecords"].contains(scene) {
                    lines += [
                        .init(id: UUID(), time: "09:00", section: "生活", sentence: "在人民公园附近停留了约 1 小时 20 分钟。",
                              sources: ["地点停留"], supplemental: false,
                              visit: .init(place: "人民公园", minutes: 80, cell: .init(latitudeHundredths: 3066, longitudeHundredths: 10406))),
                        .init(id: UUID(), time: "09:18", section: "工作", sentence: "讨论了手表录音的交互细节。",
                              sources: ["全天记录"], supplemental: false),
                        .init(id: UUID(), time: "09:20", section: "工作", sentence: "按下按钮时增加一次轻微振动。",
                              sources: ["全天记录"], supplemental: false),
                        .init(id: UUID(), time: "09:42", section: "工作", sentence: "我下午把新的设计方案发给同事。",
                              sources: ["全天记录"], supplemental: false, suggestedTask: true),
                        .init(id: UUID(), time: "10:05", section: "工作", sentence: "用手表记录「给录音增加暂停按钮」",
                              sources: ["手表录音"], supplemental: false),
                        .init(id: UUID(), time: "14:20", section: "生活", sentence: "在图书馆附近停留了约 2 小时。",
                              sources: ["地点停留"], supplemental: false,
                              visit: .init(place: "图书馆", minutes: 120, cell: .init(latitudeHundredths: 3067, longitudeHundredths: 10407))),
                        .init(id: UUID(), time: "15:42", section: "生活", sentence: "收藏「春天的旅行计划」",
                              sources: ["收藏"], supplemental: false)
                    ]
                    lines.sort { DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time) }
                }
                return (DiaryBrowser.key(day), lines)
            })
            let missing = DiaryBrowser.key(DiaryBrowser.calendar.date(byAdding: .day, value: -3, to: .now)!)
            catalog.diary?[missing] = []
            if scene == "journalReview" {
                let day = DiaryBrowser.key(DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now)!)
                catalog.diary?[day] = [
                    .init(id: UUID(), time: "09:30", section: "工作", sentence: "和团队确认青竹试点的门店范围。", sources: ["飞书"], supplemental: false),
                    .init(id: UUID(), time: "09:32", section: "工作", sentence: "记下笔记「青竹试点先收集反馈」", sources: ["笔记"], supplemental: false),
                    .init(id: UUID(), time: "09:33", section: "工作", sentence: "新建任务「整理青竹试点报价」", sources: ["新建任务"], supplemental: false),
                    .init(id: UUID(), time: "09:34", section: "工作", sentence: "收藏「青竹试点文档」", sources: ["收藏"], supplemental: false),
                    .init(id: UUID(), time: "09:35", section: "生活", sentence: "收藏「截图 · 2026年12月30日 17:39」", sources: ["收藏"], supplemental: false)
                ]
            }
            if scene == "journalNow" {
                let now = DiaryActivity.minute(.now)
                func time(_ delta: Int) -> String { DiaryDayIndex.clock(min(1439, max(0, now + delta))) }
                catalog.diary?[DiaryBrowser.key(.now)] = [
                    .init(id: UUID(), time: time(30), section: "工作", sentence: "日历安排「产品评审」", sources: ["飞书日历"], supplemental: false),
                    .init(id: UUID(), time: time(85), section: "生活", sentence: "日历安排「去河边散步」", sources: ["苹果日历"], supplemental: false),
                    .init(id: UUID(), time: time(-50), section: "工作", sentence: "日历安排「项目复盘」", sources: ["飞书日历"], supplemental: false),
                    .init(id: UUID(), time: time(-6), section: "工作", sentence: "和设计师讨论了日记的阅读体验。", sources: ["微信"], supplemental: false)
                ]
            }
            if scene == "journalSingle" {
                catalog.diary?[DiaryBrowser.key(.now)] = [
                    .init(id: UUID(), time: "00:00", section: "生活", sentence: "路过一棵开花的树。", sources: [], supplemental: false)
                ]
            }
            if scene == "journalDaylight" {
                let itinerary = [
                    ("07:42", "沿湖走了一小段，雾还没散。"),
                    ("10:20", "在街角的咖啡店写下了几段想法。"),
                    ("14:26", "和朋友讨论了最近拍的照片。"),
                    ("17:18", "夕阳把水面染成了金色。"),
                    ("18:42", "沿着湖边走回来，路灯亮了。"),
                    ("20:16", "回到家，把书桌收拾好。"),
                    ("22:36", "合上书，窗外只剩几盏灯。")
                ]
                let yesterday = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now)!
                catalog.diary?[DiaryBrowser.key(yesterday)] = itinerary.map { time, text in
                    .init(id: UUID(), time: time, section: "生活", sentence: text, sources: ["笔记"], supplemental: false)
                } + [
                    .init(id: UUID(), time: "07:30", section: "生活", sentence: "在湖边停留了约 30 分钟。",
                          sources: ["地点停留"], supplemental: false,
                          visit: .init(place: "湖边", minutes: 30, cell: .init(latitudeHundredths: 3025, longitudeHundredths: 12015)))
                ]
            }
            if scene == "journalClock" {
                let minute = DiaryActivity.minute(.now)
                catalog.diary?[DiaryBrowser.key(.now)] = [
                    .init(id: UUID(), time: "00:00", section: "生活", sentence: "翻开今年的第一本书。", sources: ["笔记"], supplemental: false),
                    .init(id: UUID(), time: DiaryDayIndex.clock(minute), section: "工作",
                          sentence: "用手表记录「明天先不说按钮在哪儿，看看大家能不能自己找到原话。」", sources: ["手表录音"], supplemental: false),
                    .init(id: UUID(), time: "23:59", section: "工作", sentence: "日程安排，等待确认。", sources: ["飞书日历"], supplemental: false),
                    .init(id: UUID(), time: "下午", section: "生活", sentence: "买了两盆薄荷。", sources: ["微信"], supplemental: false)
                ]
            }
            catalog.diaryStatus = [missing: .init(waitingForWeChat: true, waitingForFeishu: false, latestWeChatDay: nil)]
        }
        // A dummy (unresolvable) bookmark enables the normal read-only catalog cache.
        prefs.set(Data(), forKey: "recordsSync.folderBookmark")
        prefs.set(try! JSONEncoder().encode(catalog), forKey: "recordsSync.browseCatalog")
        // A previous test may intentionally leave its editor open. Never
        // restore that draft or its attachment folders in a different launch.
        let fixture = Self.documents.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        let store = CaptureStore(fileURL: fixture.appendingPathComponent("records.json"))
        if scene == "emptyGuide" || scene == "emptySyncPair" {
            // Use a real empty profile, not the cached synthetic desktop catalog.
            prefs.removeObject(forKey: "recordsSync.folderBookmark")
            prefs.removeObject(forKey: "recordsSync.browseCatalog")
        }
        if scene.hasPrefix("empty") {
            self.store = store
            sync = CaptureFolderSync(store: store)
            watch = PhoneWatchVoiceInbox(store: store, sync: sync)
            if scene == "emptySyncPair" {
                // Simulator-only stand-in for the user-confirmed folder. A Mac
                // test peer can exchange real snapshots inside this fixture.
                let folder = Self.documents.appendingPathComponent("同步验收", isDirectory: true)
                try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                _ = store.add("手机新用户验收笔记", kindOverride: .thought)
                sync.connect(to: folder)
            }
            return
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func offset(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today)! }
        func task(_ name: String, _ days: Int?, _ frequency: TaskRecurrence.Frequency? = nil, _ topic: String = "life", _ body: String = "") -> Capture {
            store.add(name, kindOverride: .task, inferDueDate: false, fallbackDueDate: days.map(offset),
                      taskRecurrence: frequency.map { .init(frequency: $0) },
                      formattedBody: (name, body), topicID: topic)!
        }
        let long = task("整理周末徒步的路线和集合地点，确认两条路线分别需要多长时间", -12, .monthly, "life",
                        "先看天气预报，再把路线和集合时间发到群里，提醒大家带好雨具。")
        _ = task("给阳台的迷迭香浇水", -11, .weekly)
        _ = task("准备生日礼物", -3, .yearly)
        if scene == "contextSearch" {
            _ = task("微信 试用", nil)
            _ = task("收集反馈", nil, nil, "work", "先核对周报\n整理会议纪要\n微信试用的招募名单已经确认")
        }
        _ = task("整理产品评审记录", 1, nil, "work", "补充试用反馈和改版建议")
        _ = task("和设计师确认第一版细节", 4, .monthly, "work")
        _ = task("预订假期的车票", 14)
        _ = task("读完《设计心理学》", nil, nil, "reading")
        let done = task("给自行车打气", -1)
        if scene == "completionHistory" {
            store.toggleCompleted(done.id, now: today)
            for (title, days, hour) in [("今天刚刚完成", 0, 1), ("昨天已处理", -1, 4),
                                       ("本周已处理", -4, 12), ("上个月已处理", -33, 9)] {
                let entry = task(title, -35)
                store.toggleCompleted(entry.id, now: offset(days).addingTimeInterval(Double(hour) * 3600))
            }
        } else {
            store.toggleCompleted(done.id)
        }
        let notes = [
            ("收集灵感的方式", "一句话先记下来，整理留给稍后的自己。"),
            ("花市随想", "在窗台留一小块地方种薄荷和迷迭香。"),
            ("设计走查", "检查图标与文字的对齐方式。\n\n- [ ] 任务列表\n- [ ] 编辑状态")
        ]
        for (i, entry) in notes.enumerated() {
            let date = [offset(-4), offset(-1), Date()][i]
            let note = Capture(id: UUID(), text: entry.0, kind: .thought, link: nil, createdAt: date, dueDate: nil,
                               completed: false, updatedAt: date, noteTitle: entry.0, noteMarkdown: entry.1,
                               topicAssignment: i == 1 ? nil : .init(category: .idea, topicID: "design", changedAt: date),
                               quickMemoText: entry.0 + "\n" + entry.1,
                               origin: scene.hasPrefix("profile") ? .phoneInput : nil)
            precondition(store.importRecords([note]) == 1)
            if scene == "memo" && i == 2 { prefs.set(note.id.uuidString, forKey: "phone.workspace.detail") }
        }
        let bookmark = store.add("周末阅读", kindOverride: .article, formattedBody: ("城市建筑手绘地图", "周末沿着河边慢慢走"))
        if scene == "bookmarkDetail" { prefs.set(bookmark?.id.uuidString, forKey: "phone.workspace.detail") }
        _ = store.add("灵感", kindOverride: .article, formattedBody: ("色彩与版式", "用层级与留白组织信息"))
        _ = store.add("阅读", link: URL(string: "https://example.org/reading"), kindOverride: .article,
                      formattedBody: ("本月书单", "设计、旅行与摄影"))
        if board {
            for (topic, names) in [
                ("design", ["加快录入", "如何让手表录音更方便"]),
                ("outdoor", ["徒步路线与海拔", "大理的春天"]),
                ("books", ["重读《小王子》"])
            ] {
                for name in names {
                    _ = store.add(name, kindOverride: .thought, topicID: topic, quickMemoText: name)
                }
            }
            _ = store.add("预约周末的展览", kindOverride: .task)
            _ = store.add("杭州的秋天", kindOverride: .article, topicID: "places")
            _ = store.add("西湖骑行路线", kindOverride: .article, topicID: "places")
            _ = store.add("图标设计手册", kindOverride: .article, topicID: "inspiration")
            if scene == "categoryDual" {
                // Control rows matching only one axis of the task and bookmark filters.
                _ = task("归还借阅的书", 1, nil, "reading")
                let date = offset(-1)
                let old = Capture(id: UUID(), text: "昨天的公园", kind: .article, link: nil, createdAt: date,
                                  dueDate: nil, completed: false, updatedAt: date,
                                  topicAssignment: .init(category: .collection, topicID: "places", changedAt: date))
                precondition(store.importRecords([old]) == 1)
            }
        } else if scene == "filing" {
            for (name, titles) in [
                ("产品设计", ["首屏按钮与图标间距", "加快录入", "如何让手表录音更方便", "新用户初次使用的引导流程"]),
                ("户外旅行", ["徒步路线与海拔", "大理的春天"]),
                ("阅读计划", ["重读《小王子》", "周末读书会"]),
                ("美食烹饪", ["周日的披萨配方"])
            ] {
                for title in titles {
                    let text = "\(title)\n\(name) · \(name.prefix(2)) \(name.suffix(2))"
                    _ = store.add(text, kindOverride: .thought, quickMemoText: text)
                }
            }
            for text in ["明天联系产品经理", "明天联系产品经理"] {
                _ = store.add(text, kindOverride: .thought, quickMemoText: text)
            }
        } else if ["knowledge", "recap"].contains(scene) {
            for text in ["产品设计 · 首屏按钮与图标间距", "产品设计 · 加快录入", "明天联系产品经理", "明天联系产品经理"] {
                _ = store.add(text, kindOverride: .thought, quickMemoText: text)
            }
        }
        if ["detail", "overlap", "parallel"].contains(scene) { prefs.set(long.id.uuidString, forKey: "phone.workspace.detail") }
        if ["imageMemo", "imageTask", "imageBookmark"].contains(scene) {
            let bounds = CGRect(x: 0, y: 0, width: 240, height: 540)
            let png = UIGraphicsImageRenderer(bounds: bounds).pngData { ctx in
                UIColor.systemBlue.setFill()
                ctx.fill(bounds)
                UIColor.systemOrange.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 12))
                ctx.fill(CGRect(x: 0, y: 528, width: 240, height: 12))
            }
            let file = Self.documents.appendingPathComponent("capture.png")
            try! png.write(to: file)
            let record = store.add("截图 · 2026年12月25日 10:11", kindOverride: .article,
                                   attachment: scene == "imageTask" ? .image(png) : .files([file]),
                                   origin: .phoneScreenshot)!
            let target: CaptureCategory = scene == "imageMemo" ? .idea : scene == "imageTask" ? .task : .collection
            if target != .collection { precondition(store.setCategory(target, for: record.id)) }
            prefs.set(target.rawValue, forKey: "phone.workspace.page")
            prefs.set(record.id.uuidString, forKey: "phone.workspace.detail")
        }
        if ["media", "duplicateImages", "video", "web", "webError"].contains(scene) {
            let url = Self.documents.appendingPathComponent("Attachments", isDirectory: true)
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let record: Capture
            if scene == "web" || scene == "webError" {
                let base = ProcessInfo.processInfo.environment["LOCAL_READER_FIXTURE"]!
                let address = URL(string: base + (scene == "web" ? "/article" : "/empty"))!
                record = store.add("网页阅读", link: address, kindOverride: .article)!
            } else if scene == "video" {
                let movie = Bundle.main.url(forResource: "VideoFixture", withExtension: "mp4")!
                let file = url.appendingPathComponent(UUID().uuidString + ".mp4")
                try! FileManager.default.copyItem(at: movie, to: file)
                record = store.add("短片", kindOverride: .article, attachment: .files([file]))!
            } else {
                let image = url.appendingPathComponent("sample.png")
                let document = url.appendingPathComponent("sample.pdf")
                let bounds = CGRect(x: 0, y: 0, width: 360, height: 240)
                let png = UIGraphicsImageRenderer(bounds: bounds).pngData { ctx in
                    UIColor.systemBlue.setFill()
                    ctx.fill(bounds)
                }
                try! png.write(to: image)
                let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
                    ctx.beginPage()
                    ("出行计划" as NSString).draw(at: CGPoint(x: 20, y: 30), withAttributes: nil)
                }
                try! pdf.write(to: document)
                let files = scene == "duplicateImages" ? [image, image] : [image, document]
                record = store.add("周末安排", kindOverride: .article, attachment: .files(files))!
            }
            prefs.set("collection", forKey: "phone.workspace.page")
            prefs.set(record.id.uuidString, forKey: "phone.workspace.detail")
        }
        self.store = store
        sync = CaptureFolderSync(store: store)
        if scene == "watchVoiceDelete" {
            // Only exercise the fixture's private spool. No microphone or paired watch.
            precondition(Bundle.main.bundleIdentifier == "org.suishouji.fixture.Walkthrough")
            let spool = WatchVoiceSpool.local
            let key = "fixture.watchRecording"
            if let old = prefs.string(forKey: key).flatMap(UUID.init(uuidString:)) {
                try? spool.remove(old)
            }
            let entry = WatchVoiceRecording()
            prefs.set(entry.id.uuidString, forKey: key)
            try! Data([1, 2]).write(to: spool.makeRecording(entry))
            struct DeferredRetry: Encodable {
                let reason = "timeout"
                let after = Date.distantFuture
            }
            prefs.set(try! JSONEncoder().encode([entry.id: DeferredRetry()]), forKey: "watchVoice.retries.v1")
        }
        watch = PhoneWatchVoiceInbox(store: store, sync: sync)
        if scene == "journalLive" || scene == "liveToolbar" || scene == "liveOffline" {
            // No Keychain entry, no packets and no connection to a real watch.
            CaptureModelPreferences.select(nil, in: prefs)
            if scene == "liveOffline" {
                let metadata = try! JSONSerialization.data(withJSONObject: [
                    "provider": "deepSeek", "model": "deepseek-flash",
                    "baseURL": "https://api.deepseek.com", "approvalID": UUID().uuidString
                ])
                prefs.set(metadata, forKey: "com.neven.suishouinbox.capture-model.v1.deepSeek")
                CaptureModelPreferences.select(try! JSONDecoder().decode(CaptureModelConfig.self, from: metadata), in: prefs)
            }
            let live = watch.dayLive
            let id = UUID(), start = Date().addingTimeInterval(-500)
            live.send = { [weak live] request in
                let phase: WatchDayState.Phase
                switch request.action {
                case .pause: phase = .paused
                case .resume: phase = .recording
                case .stop: phase = .ended
                case .beginMark: phase = .marked
                case .saveMark: phase = .recording
                default: return
                }
                live?.receive(.init(session: id, start: start, elapsed: 500, phase: phase, limited: false, markID: phase == .marked ? UUID() : nil))
            }
            live.link(scene != "liveOffline")
            live.receive(.init(session: id, start: start, elapsed: 500, phase: .recording, limited: false))
            for index in 0..<10 {
                live.complete(.init(startedAt: start.addingTimeInterval(Double(index * 48)), isAmbient: true),
                              text: "第\(index + 1)段，今天我们讨论了日记时间轴的展示。先验证一下手表录音的文字能否自动跟随。")
            }
        }
        if scene == "watchVoiceDelete" { watch.loadFixtureRecordings() }
    }

    var body: some Scene {
        WindowGroup {
            PhoneInboxView(store: store, folderSync: sync, watchVoice: watch)
                .task {
                    if Self.scene == "emptySyncPair" { await sync.runWhileOpen() }
                    if Self.scene == "backTapDemo", await Self.waitForDemo() {
                        showingBackTapGuide = true
                        try? await Task.sleep(for: .seconds(8))
                        Self.finishDemo()
                    } else if Self.scene == "backTapTested" {
                        showingBackTapGuide = true
                    }
                }
                .sheet(isPresented: $showingBackTapGuide) {
                    NavigationStack { BackTapGuide() }
                        .preferredColorScheme(Self.dark ? .dark : .light)
                }
                .sheet(isPresented: .constant(["screenshotShare", "webShare"].contains(Self.scene))) {
                    let share = Self.scene == "webShare"
                        ? SharedCapture(fragments: ["今天更新的分析报告"], urls: [URL(string: "https://example.org/article")!],
                                        note: "明天下午三点发送给团队\n确认收件人")
                        : SharedCapture(filenames: ["截屏 2024-03-11 09.30.00.png"])
                    ShareSession.shareFixture(share)
                        .presentationDetents([.medium, .large])
                }
                // Latch even a brief dismissal between two XCUI taps. A keyboard
                // that has already reappeared would otherwise pass both checks.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if ProcessInfo.processInfo.environment["CHECK_KEYBOARD_HANDOFF"] == "1" { keyboardWasShown = true }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                    if keyboardWasShown { keyboardWasDismissed = true }
                }
                .overlay(alignment: .top) {
                    if keyboardWasDismissed {
                        Text("键盘曾收起").accessibilityIdentifier("fixtureKeyboardDismissed").allowsHitTesting(false)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    guard ["overlap", "parallel"].contains(Self.scene),
                          var remote = store.records.first(where: { $0.text.hasPrefix("整理周末徒步") }) else { return }
                    if Self.scene == "overlap" { remote.text = "Desktop revision" }
                    else { remote.taskMarkdown = "Desktop body" }
                    precondition(store.update(remote, preserveDueDate: true))
                }
                // A forced presentation scheme also fixes the status-bar ink.
                // The diary harness uses the simulator's real appearance.
                .preferredColorScheme(Self.scene.hasPrefix("journal") ? nil : (Self.dark ? .dark : .light))
                .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
                .dynamicTypeSize(["large", "holdLarge", "profileLarge", "journalLarge"].contains(Self.scene) ? .accessibility1 : .large)
        }
    }
}

#if PHONE_INBOX_SNAPSHOTS
@MainActor private final class PhoneRecorder: ObservableObject {
    enum Phase { case preparing, recording, draft, empty }
    @Published var phase = Phase.preparing
    @Published var preview: QuickVoiceTake?
    var seconds = 2
    var liveText = "明天下午 3:00给客户打电话，确认合作方案。"
    let message = ""
    var levels = Array(repeating: CGFloat(0.5), count: 31)
    func open(_ store: CaptureStore, target: PhoneVoiceDraft.Target, quick: Bool, catalog: CaptureBrowseCatalog?) async {
        if PhoneInboxSnapshots.scene == "voiceReview" { phase = .draft; return }
        let draft = try! PhoneVoiceDraft.make(in: store.localDirectory, target: target)
        try! Data([1]).write(to: draft.url)
        if target.category == .collection { liveText = "明天要读的行业报告" }
        preview = QuickVoiceTake(text: liveText, draft: draft, catalog: catalog)
        phase = .recording
    }
    func presentRecorder() {}
    func abandonHold(keep: Bool) {
        if let preview { try! preview.draft.discard() }
        phase = .empty
    }
    func finishQuick(_ store: CaptureStore, editing: Bool, catalog: CaptureBrowseCatalog?,
                     completed: @escaping (QuickVoiceResult) -> Void) {
        guard let preview else { completed(.empty); return }
        if editing {
            completed(.edit(.init(draft: preview.draft, text: liveText, task: preview.intent.items.first)))
        } else {
            completed(.saved(try! preview.commit(to: store, catalog: catalog)))
        }
    }
}

private struct PhoneVoiceLevel: View {
    let levels: [CGFloat]
    var body: some View { Image(systemName: "waveform") }
}

// Match the recorder sheet's initializer without linking the microphone implementation.
private struct PhoneVoiceCapture: View {
    let store: CaptureStore
    let target: PhoneVoiceDraft.Target
    let sync: CaptureFolderSync
    let recorder: PhoneRecorder?
    let saved: (Capture, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var logged = false
    @State private var sample: PhoneVoiceDraft?

    @ViewBuilder var body: some View {
        if PhoneInboxSnapshots.scene == "voiceReview" {
            if let sample {
                let plan = VoiceTaskPlan.load(sample) ?? VoiceTaskPlan(recordingID: sample.id,
                    text: "明天上午九点提醒我回复客户邮件，设为高优先级。下午三点给小李打电话，晚上八点取快递。", ai: true)
                VoiceTaskReview(store: store, draft: sample, plan: plan, sync: sync, saved: saved)
            } else {
                ProgressView().onAppear {
                    let folder = PhoneVoiceDraft.directory(store.localDirectory)
                    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if let previous = try! PhoneVoiceDraft.pending(in: store).first {
                        sample = previous
                    } else {
                        let draft = try! PhoneVoiceDraft.make(in: store.localDirectory, target: target)
                        try! Data([1]).write(to: draft.url)
                        sample = draft
                    }
                }
            }
        } else { feedback }
    }

    private var feedback: some View {
        VStack(spacing: 24) {
            Text("语音录入")
            Text("语音录入面板").accessibilityIdentifier("fixtureVoiceMode")
            Button("关闭") { dismiss() }
        }
        .onAppear {
            guard !logged else { return }
            logged = true
            let url = PhoneInboxSnapshots.documents.appendingPathComponent("voice-triggers.txt")
            var log = (try? Data(contentsOf: url)) ?? Data()
            log.append(Data((PhoneInboxSnapshots.scene + "\n").utf8))
            try! log.write(to: url, options: .atomic)
        }
    }
}
#endif

// Appended to a test-only copy of PhoneInboxView so no preview switches or launch
// arguments are shipped in the production application.
private extension PhoneNewEntry {
    static func seedDeleteDraft(directory: URL, scope: String) throws {
        let paragraph = String(repeating: "先检查文字，再决定是否保留。", count: 4)
        let text = (["保留开头"] + Array(repeating: paragraph, count: 4)).joined(separator: "\n\n") + "尾"
        let draft = Draft(id: UUID(), text: text, topic: nil, date: nil, automatic: false,
                          precision: .allDay, recurrence: nil, attachment: nil, folders: [])
        try PhoneEntryDraftFile(directory: directory, scope: scope).write(draft)
    }

    static func seedAttachmentDraft(directory: URL, scope: String) throws {
        let input = directory.appendingPathComponent("entry-test.txt")
        try Data("Fixture".utf8).write(to: input)
        let imported = try RecordAttachmentPicker.importFiles([input], addingTo: nil,
            directory: directory.appendingPathComponent("Attachments", isDirectory: true))
        let draft = Draft(id: UUID(), text: "", topic: nil, date: nil, automatic: false,
                          precision: .allDay, recurrence: nil, attachment: imported.attachment,
                          folders: [UUID(uuidString: imported.directory.lastPathComponent)!])
        try PhoneEntryDraftFile(directory: directory, scope: scope).write(draft)
    }
}

private extension PhoneInboxView {
    func showSnapshot() async {
        let scene = PhoneInboxSnapshots.scene
        for module in NevenModule.allCases {
            for selected in [false, true] {
                let name = module.asset(selected: selected)
                precondition(UIImage(named: name) != nil, "Missing module icon: " + name)
            }
        }
        if ["today", "large", "drawer", "new", "schedule", "hold", "holdDemo", "tip"].contains(scene) {
            selections = [.task: InboxSmartFilter.taskToday.rawValue]
        }
        if scene == "filing" || scene == "chat" { selections = [.idea: InboxSmartFilter.ideaUnsorted.rawValue] }
        if scene == "recap" { selections = [.idea: InboxSmartFilter.memoWeek.rawValue] }
        if scene == "priority" { selections = [.task: InboxSmartFilter.taskToday.rawValue] }
        if scene == "filteredProject" {
            selections = [.task: "reading"]
            timeByScope[scope.key] = .taskUndated
        }
        try? await Task.sleep(for: .milliseconds(250))
        // Seed only the simulator's local pasteboard. The UI test must still
        // long-press and use the system Paste menu on the empty editor.
        if let sample = ProcessInfo.processInfo.environment["ENTRY_PASTE_SAMPLE"] {
            UIPasteboard.general.setItems([["public.utf8-plain-text": sample]],
                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        }
        switch scene {
        case "chat", "filing", "recap", "priority", "knowledge":
            openConversation(scope, terms: [])
            try? await Task.sleep(for: .milliseconds(650))
            precondition(insight?.records.isEmpty == true && chatPreview == nil && chatHeight == .medium)
            if scene == "chat" && ProcessInfo.processInfo.environment["SNAPSHOT_MARKDOWN"] == "1" {
                chatHeight = .large
                AIResponseFixture.verify()
                conversations.seedMarkdownReply()
            } else if scene != "chat" {
                chatPreview = scope.insightRequest(records: store.records, terms: [])
                try? await Task.sleep(for: .milliseconds(800))
            }
        case "voicePreview": startVoice(holding: true)
        case "drawer":
            if ProcessInfo.processInfo.environment["COLLAPSE_DRAWER_SECTIONS"] == "1" {
                sectionVisibility = Dictionary(uniqueKeysWithValues: scope.sections.map { ($0.id, false) })
                selections = [.task: InboxSmartFilter.taskUnsorted.rawValue]
            }
            setCategories(open: true)
        case "profile", "profileLarge":
            setCategories(open: true)
            try? await Task.sleep(for: .milliseconds(320))
            showingProfile = true
        case "new", "quickNote", "quickTask", "quickCollection": creation = EntryRequest(scope: scope)
        case "entryDelete":
            try! PhoneNewEntry.seedDeleteDraft(directory: store.localDirectory, scope: scope.key)
            creation = EntryRequest(scope: scope)
        case "entryAttachment":
            try! PhoneNewEntry.seedAttachmentDraft(directory: store.localDirectory, scope: scope.key)
            creation = EntryRequest(scope: scope)
        case "search": toggleSearch()
        case "contextSearch":
            toggleSearch()
            searchType = .all
            search = "微信 试用"
        case "schedule":
            if let first = store.records.first(where: { $0.category == .task && $0.taskRecurrence != nil }) {
                rowAction = .schedule(first.id)
            }
        default: break
        }
        let quick = ["new", "quickNote", "quickTask", "quickCollection"].contains(scene)
        if quick || ["memo", "detail", "bookmarkDetail"].contains(scene) {
            let sample = scene == "quickNote" || scene == "quickTask" ? "明天下午三点 和客户讨论产品方案" : nil
            // Wait for autofocus in quick entry or a fully loaded rich editor.
            for _ in 0..<80 {
                let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                let input = windows.lazy.compactMap { snapshotEditor($0, quick: quick) }.first
                if let native = input as? UITextView, native.isFirstResponder {
                    if let sample, !native.hasText { native.insertText(sample) }
                    break
                }
                if let editor = input as? WKWebView,
                   !editor.isLoading, let ready = try? await editor.evaluateJavaScript(
                        "document.readyState === 'complete' && !!noteInput.dataset.placeholder"
                   ) as? Bool, ready {
                    if let sample {
                        _ = try? await editor.callAsyncJavaScript(
                            "focusPhone(); if (!currentMarkdown()) document.execCommand('insertText', false, sample)",
                            arguments: ["sample": sample], in: nil, in: .page)
                    }
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        try? await Task.sleep(for: .milliseconds(scene == "new" ? 1150 : 680))
        let marker = PhoneInboxSnapshots.documents.appendingPathComponent(scene + ".ready")
        try? Data(scene.utf8).write(to: marker, options: .atomic)
        if scene == "completeDemo", await PhoneInboxSnapshots.waitForDemo() {
            for title in ["给阳台的迷迭香浇水", "准备生日礼物"] {
                try? await Task.sleep(for: .milliseconds(950))
                if let task = store.records.first(where: { $0.phoneListText.title == title }) {
                    completionMotion.toggle(task.id, store: store, reduceMotion: reduceMotion)
                }
            }
            try? await Task.sleep(for: .milliseconds(1100))
            if let undo = completionNotice {
                completionMotion.undo(undo, store: store, reduceMotion: reduceMotion)
            }
            try? await Task.sleep(for: .milliseconds(850))
            PhoneInboxSnapshots.finishDemo()
        }
        if scene == "tabDemo", await PhoneInboxSnapshots.waitForDemo() {
            for tab in [PhonePage.idea, .collection, .journal, .task, .journal, .idea, .task] {
                try? await Task.sleep(for: .milliseconds(800))
                selectPage(tab)
            }
            try? await Task.sleep(for: .milliseconds(650))
            PhoneInboxSnapshots.finishDemo()
        }
    }

    private func snapshotEditor(_ view: UIView, quick: Bool) -> UIView? {
        if quick, let text = view as? UITextView, text.isFirstResponder { return text }
        if let web = view as? WKWebView, !quick || web.accessibilityIdentifier == "phoneNewRecordText" { return web }
        for child in view.subviews {
            if let editor = snapshotEditor(child, quick: quick) { return editor }
        }
        return nil
    }
}

private extension PhoneDiary {
    func showDiarySnapshot(_ keys: [String]) {
        switch PhoneInboxSnapshots.scene {
        case "journalExample": showingExample = true
        case "journalPhotos":
            let now = DiaryActivity.minute(.now)
            example = .init(day: DiaryBrowser.key(.now), lines: [
                .init(id: UUID(), time: "00:00", section: "生活", sentence: "今天想记录一组照片。",
                      sources: ["笔记"], supplemental: false)
            ], pictures: ["咖啡店", "手表", "白板", "晚餐"].enumerated().map {
                .init(minute: max(0, now - 4 + $0.offset), caption: $0.element)
            })
            showingExample = true
        case "journalCalendar": calendarMode = true
        case "journalReview", "journalDetail", "journalLarge", "journalDaylight": if let key = keys.first { open(key) }
        case "journalChat": source = DiarySourceGroup.chat.rawValue; if let key = keys.first { open(key) }
        case "journalRecords": source = DiarySourceGroup.records.rawValue; if let key = keys.first { open(key) }
        case "journalDrawer": showDrawer(true)
        case "journalFilter": category = "工作"; source = "飞书"
        case "journalComposer": if let key = keys.first { add(key) }
        default: break
        }
    }
}
