import AppKit

@main
struct ContextFlowChecks {
    @MainActor static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(fileURL: folder.appendingPathComponent("captures.json"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15))!
        func day(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
        }
        let voice = store.add(
            "语音", capturedAt: now, kindOverride: .inbox, quickMemoText: "语音", origin: .watchVoice)!
        let clip = store.add("剪贴板", capturedAt: day(-6))!
        let older = store.add("截图", capturedAt: day(-7), origin: .phoneScreenshot)!
        let selection = store.add("划词", capturedAt: day(-29), origin: .macSelection)!
        let last = store.add("分享", capturedAt: day(-30), origin: .phoneShare)!
        _ = store.add("旧记录", capturedAt: day(-1))
        _ = store.add("自动生成", capturedAt: day(0), origin: .recurrence)
        _ = store.add("未来时间", capturedAt: day(1), origin: .macMemo)

        let group = JournalEvidence(source: .wechat, title: "", text: "群聊", links: [], isGroup: true)
        let url = URL(string: "https://applink.feishu.cn/client/vctab/open?meetingId=test")!
        let meeting = JournalEvidence(
            source: .feishu, title: "", text: "会议", links: [.init(title: "会议", url: url)])
        let combined = JournalItem(section: .work, text: "当天内容", evidence: [group, group, meeting])
        let page = JournalDay(
            items: [combined, combined, JournalItem(section: .life, text: "手动补记")],
            pending: [JournalItem(section: .work, text: "待确认", evidence: [meeting])])
        let days = ["2026-12-13": page, "2026-12-14": page]
        func current() -> FlowStatistics {
            FlowStatistics.make(
                records: store.records + [older], clipboardIDs: [clip.id], days: days, deletions: store.collectionDeletions, now: now, calendar: calendar
            )
        }
        let stats = current()
        let line = CaptureBrowseCatalog.DiaryLine(id: combined.id, time: nil, section: "工作", sentence: "测试",
            sources: ["微信", "微信", "飞书"], supplemental: false, sourceMethods: FlowStatistics.journalMethods(combined.evidence))
        let pending = CaptureBrowseCatalog.DiaryLine(id: UUID(), time: nil, section: "工作", sentence: "补充",
            sources: ["微信"], supplemental: true)
        var legacy = line
        legacy.sourceMethods = nil
        var syncedDates = [Date]()
        let synced = FlowStatistics.synced([], [], diary: ["2026-12-13": [line, line, pending],
            "2026-12-14": [line], "2026-12-06": [legacy]], now: now, calendar: calendar) { syncedDates.append($0) }
        precondition(syncedDates == [day(0), day(0)] && synced.totals == [2, 2, 4, 4])
        precondition(synced.count(.wechatGroup, 0) == 1 && synced.count(.feishuMeeting, 0) == 1)
        precondition(synced.count(.wechatChat, 2) == 1 && synced.count(.feishuJournal, 2) == 1)
        // The weekly chart uses the same receipts as the phone's source view.
        var recent: [Date] = []
        let phone = FlowStatistics.captures(store.records + [voice], [clip.id], [], now, calendar) {
            recent.append($0)
        }
        precondition(recent.sorted() == [day(-6), now] && recent.count == phone.totals[1])
        let deletedVoice = CaptureDeletion(collection: .init(date: now, origin: .watchVoice), id: voice.id, updatedAt: now)
        recent.removeAll()
        let historical = FlowStatistics.captures([], [], [deletedVoice, deletedVoice], now, calendar) { recent.append($0) }
        precondition(recent == [now] && historical.totals[1] == recent.count)
        precondition(stats.totals == [3, 4, 6, 7])
        precondition(stats.unattributed == [0, 1, 1, 1] && stats.excluded == [1, 1, 1, 1])
        precondition(stats.count(.wechatGroup, 0) == 1 && stats.count(.feishuMeeting, 0) == 1)
        precondition(stats.history([.macSelection, .macClipboard], period: 1).map(\.snippet) == ["剪贴板"])
        precondition(stats.count(.macClipboard, 1) == 1 && stats.count(.phoneScreenshot, 1) == 0)
        precondition(stats.count(.macSelection, 2) == 1 && stats.count(.phoneShare, 2) == 0)
        precondition(store.setCategory(.task, for: voice.id) && current().count(.watchVoice, 0) == 1)
        precondition(store.delete(selection.id) && current().totals.last == 7)
        precondition(current().history([.macSelection], period: 3).isEmpty)
        let replica = CaptureStore(fileURL: folder.appendingPathComponent("replica.json"))
        _ = try replica.applyFolderSync(store.folderSyncDocument!)
        precondition(replica.collectionDeletions.first?.collection?.origin == .macSelection)
        precondition(store.restoreDeleted(selection.id) && current().totals.last == 7)
        let persisted = CaptureStore(fileURL: folder.appendingPathComponent("captures.json"))
        precondition(persisted.records.first(where: { $0.id == selection.id })?.origin == .macSelection)
        precondition(persisted.delete(selection.id))
        let marker = persisted.collectionDeletions.first!
        precondition(persisted.purgeDeleted([marker.identity]))
        let reloaded = CaptureStore(fileURL: folder.appendingPathComponent("captures.json"))
        let archived = FlowStatistics.make(records: [], clipboardIDs: [], days: [:],
            deletions: reloaded.collectionDeletions, now: now, calendar: calendar)
        precondition(archived.count(.macSelection, 2) == 1 && archived.history([.macSelection], period: 3).isEmpty)
        print("PASS local days, distinct sources, clipboard back-reference, reclassification, trash & restart")

        var edited = last
        edited.origin = nil
        edited.updatedAt = last.updatedAt.addingTimeInterval(1)
        edited.text = "旧客户端编辑"
        let before = CaptureDocument(records: [last])
        let after = CaptureDocument(records: [edited])
        for pair in [[before, after], [after, before]] {
            let result = try CaptureDocument.reconcile(pair)
            precondition(
                result.records.count == 1 && result.records[0].origin == .phoneShare
                    && result.records[0].text == edited.text)
        }
        var equal = older
        equal.origin = nil
        _ = try store.applyFolderSync(CaptureDocument(records: [equal]))
        precondition(store.records.first(where: { $0.id == older.id })?.origin == .phoneScreenshot)
        var future = last
        future.origin = .init(source: "future", method: "scan")
        let decoded = try JSONDecoder().decode(Capture.self, from: JSONEncoder().encode(future))
        precondition(decoded.origin == future.origin)
        print("PASS origin survives cross-device edits, old clients, identical revision, unknown future method")

        var frame = FlowFrame()
        frame.stats = stats
        frame.loaded = true
        let lib = stats.library
        let counts = lib.counts[3]
        precondition(counts.days == 1 && counts.entries == 7)
        precondition(counts.sources[.wechat] == 1 && counts.sources[.feishu] == 1)
        precondition(counts.diaryDays == [.wechat: 1, .feishu: 1])
        precondition(counts.routes[.watch] == [.note: 1])
        precondition(FlowSource.allCases == [.watch, .phone, .mac, .wechat, .feishu])
        precondition(counts.sources[.mac] == 2 && counts.sources[.phone] == 2)
        precondition(lib.history(.source(.mac), period: 1).map(\.id.link) == [.record(clip.id)])
        let phoneClip = store.add("手机粘贴", capturedAt: now, origin: .phoneClipboard)!
        let macClip = store.add("电脑粘贴", capturedAt: now, origin: .macClipboard)!
        let mixed = FlowStatistics.make(records: [phoneClip, macClip, clip], clipboardIDs: [clip.id, phoneClip.id, macClip.id],
                                        days: [:], now: now, calendar: calendar)
        precondition(mixed.library.counts[1].sources == [.mac: 2, .phone: 1])
        precondition(mixed.library.counts[1].entries == 3)
        precondition(mixed.count(.macClipboard, 1) == 2 && mixed.count(.phoneClipboard, 1) == 1)
        precondition(mixed.library.history(.source(.phone), period: 1).map(\.id.link) == [.record(phoneClip.id)])
        precondition(archived.library.rows.isEmpty && current().library.counts[0].routes[.watch] == [.task: 1])
        precondition(lib.history(.source(.watch), period: 0).first?.id.link == .record(voice.id))
        precondition(lib.history(.destination(.diary), period: 0).count == 2)
        precondition(lib.history(.source(.feishu), period: 0).first?.id.link == .journal("2026-12-13"))
        for p in flowPeriods.indices {
            frame.period = p
            for s in FlowSource.allCases {
                let rows = lib.history(.source(s), period: p)
                frame.setFocus(.source(s))
                precondition(frame.amount(s) == rows.count)
                for d in FlowDestination.allCases {
                    let part = rows.filter { $0.destination == d }
                    precondition(frame.matches(d) == !part.isEmpty)
                    precondition(frame.amount(d) == Set(part.map(\.id.link)).count)
                }
            }
            for d in FlowDestination.allCases {
                frame.setFocus(.destination(d))
                let rows = lib.history(.destination(d), period: p)
                for s in FlowSource.allCases {
                    precondition(frame.amount(s) == rows.filter { $0.sources.contains(s) }.count)
                    precondition(frame.matches(s) == (frame.amount(s) > 0))
                }
            }
        }
        frame.setFocus(nil)
        frame.time = 0
        var beats = Set<FlowStory>()
        for _ in 0..<260 {
            if let scene = frame.scene { beats.insert(scene) }
            frame.advance(1/30)
        }
        precondition(beats == [.voice, .schedule, .article, .journal] && !frame.active && !frame.intro)
        precondition(FlowStory.allCases.map(\.destination) == FlowDestination.allCases)
        precondition(Set(beats.flatMap(\.sources)) == Set(FlowSource.allCases))
        frame.setFocus(.source(.mac))
        precondition(frame.active)
        frame.advance(0.7)
        precondition(!frame.active)
        print("PASS bidirectional counts and links, mixed sources, one diary per date, device clipboard methods, four scenes, idle stop")
        checkAnimationControls(stats)
    }

    @MainActor private static func checkAnimationControls(_ stats: FlowStatistics) {
        _ = NSApplication.shared
        let suite = "ContextFlow.Test." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let rect = R(origin: .zero, size: flowCanvas)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let board = FlowBoard(frame: rect)
        precondition(FlowDestination.allCases.map(\.module) == [.note, .task, .bookmark, .diary])
        for source in FlowSource.allCases {
            switch source.glyph {
            case .device(let device):
                precondition([FlowSource.watch, .phone, .mac].contains(source))
                for path in [device.outline, device.detail] {
                    precondition(!path.isEmpty && CGRect(x: 1, y: 1, width: 22, height: 22).contains(path.boundingBoxOfPath))
                }
            case .wechat: precondition(source == .wechat)
            case .feishu: precondition(source == .feishu)
            }
        }
        for d in FlowDestination.allCases {
            for selected in [false, true] {
                precondition(SuishouBrand.asset(d.module.asset(selected: selected)) != nil)
            }
        }
        precondition(InboxSmartFilter.taskAll.sidebarIcon == .module(.task))
        precondition(InboxSmartFilter.taskCompleted.sidebarIcon == .completed)
        precondition(InboxSmartFilter.taskNextSeven.sidebarIcon == .week(forward: true))
        precondition(InboxSmartFilter.memoWeek.sidebarIcon == .week(forward: false))
        for f in [InboxSmartFilter.taskToday, .ideaToday, .collectionToday] { precondition(f.sidebarIcon == .today) }
        precondition(InboxSmartFilter.ideaYesterday.sidebarIcon == InboxSmartFilter.collectionYesterday.sidebarIcon)
        precondition(InboxSmartFilter.ideaUnsorted.sidebarIcon == InboxSmartFilter.collectionUnsorted.sidebarIcon)
        // The center is now rendered by the canvas. Every route meets the same dot.
        for size in [flowCanvas, CGSize(width: 775, height: 545)] {
            let layout = FlowLayout(size)
            precondition(FlowSource.allCases.allSatisfy { layout.incoming($0).d == layout.markDot })
            precondition(FlowDestination.allCases.allSatisfy { layout.outgoing($0).a == layout.markDot })
        }
        window.contentView = board
        board.display(stats)
        board.f.reduced = false
        board.playIntroIfNeeded(defaults: prefs)
        precondition(board.f.intro)
        board.performHit(.pause)
        precondition(!board.f.active && board.f.paused)
        board.performHit(.pause)
        precondition(board.f.active)
        board.performHit(.restart)
        board.playIntroIfNeeded(defaults: prefs)
        precondition(!board.f.intro && !board.f.active)
        board.performHit(.restart)
        precondition(board.f.intro)
        board.performHit(.period(1))
        precondition(board.f.period == 1 && !board.f.intro)
        let back = board.subviews.compactMap { $0 as? NSButton }.first { $0.title == "返回" }!
        var returns = 0
        board.onReturn = { returns += 1 }
        for size in [flowCanvas, CGSize(width: 775, height: 545), CGSize(width: 820, height: 535),
                     CGSize(width: 1580, height: 1040), CGSize(width: 660, height: 720)] {
            window.setContentSize(size)
            board.layoutSubtreeIfNeeded()
            precondition(!back.frame.isEmpty)
            for hit in board.f.controls {
                let box = board.f.layout.viewBox(hit)
                precondition(board.bounds.insetBy(dx: -1, dy: -1).contains(box))
                precondition(board.f.hit(box.flowCenter) == hit)
                let point = board.convert(box.flowCenter, to: nil)
                let event = NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                board.mouseMoved(with: event)
                if case .node(let e) = hit { precondition(board.f.hover == e) }
                else { precondition(board.f.hover == nil) }
            }
        }
        board.f.reduced = true
        board.performHit(.restart)
        for scene in FlowStory.allCases {
            precondition(board.f.scene == scene && !board.f.active)
            board.performHit(.pause)
        }
        precondition(!board.f.intro)
        board.highlight(.source(.watch))
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        board.keyDown(with: key)
        back.performClick(nil)
        precondition(returns == 2)
        board.shutdown()
        precondition(board.ticker == nil && board.pop == nil && board.onReturn == nil && board.onOpen == nil)
        print("PASS first open, pause/skip, replay, reduced motion, hit areas and hover across five sizes, Back/Escape and teardown")
    }
}
