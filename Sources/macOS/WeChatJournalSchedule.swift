import AppKit
import Combine
import Foundation

@MainActor
final class WeChatJournalSchedule: ObservableObject {
    enum Sources: String {
        case wechat, feishu, both, local

        var usesWeChat: Bool { self == .wechat || self == .both }
        var usesFeishu: Bool { self == .feishu || self == .both }
    }

    static let documentKey = "journal.feishu.document"
    static let shared = WeChatJournalSchedule(
        defaults: .standard, store: .shared,
        launchAgent: WorkspaceConfiguration.current.localJournalSourcesEnabled
            ? WeChatJournalLaunchAgent.forCurrentBundle() : nil,
        materialUpdater: JournalMaterialUpdater.installed(.standard),
        maintainFeishu: { await FeishuConnection.shared.maintainJournalConnection() },
        clearAlert: { day in JournalAlerts.shared.clear(day: day) },
        notify: { day, body in await JournalAlerts.shared.send(day: day, body: body) }
    )

    private struct Progress: Codable {
        var session: UUID
        let firstDay: Date
        var nextDay: Date
        var pending: [Date: Date]
        var reviewDay: Date
        var nextReviewAt: Date
        var checksSourceCoverage: Bool?
        var feishuChecked: [String: Date]?
        var wechatChecked: [String: Date]?
        // Keep retries and late imports on the same authorization as the
        // first attempt. Store only a random identifier, never credentials.
        var journalGrants: [String: String]?
        var morningReview: JournalMorning.Review?
        var material: MaterialCheck?
        var materialStart: Date?
    }

    private struct MaterialCheck: Codable {
        let day: String
        let pin: String
        let count: Int?
        let retries: Int
        let retryAt: Date?
        var failure: JournalMaterialUpdater.Failure?
        var externallyVerified: Bool?
        var label: String {
            if let failure {
                let external = externallyVerified == true ? "已核对当天外部导出。" : ""
                return day + " · " + external + (failure.errorDescription ?? "本机更新失败。")
            }
            if let count { return day + " · 已在本机更新，核对 " + String(count) + " 条消息" }
            return day + " · 素材更新未完成，将自动重试"
        }
    }

    static let publisherKey = "journal.wechat.localPublisher.v1"
    @Published private(set) var updatesWeChatLocally = false
    @Published private(set) var materialStatus = ""
    private let materialUpdater: JournalMaterialUpdater?
    private let maintainFeishu: @MainActor () async -> Void
    private var maintenance: Task<Void, Never>?
    private var nextMaintenance = Date.distantPast
    @Published private(set) var preparing = false
    var localUpdateProblem: JournalMaterialUpdater.Failure? {
        updatesWeChatLocally ? progress?.material?.failure : nil
    }

    func retryLocalUpdate() async {
        guard enabled, updatesWeChatLocally, !initialRun, !processingDay, !reviewing, !preparing, !store.isWorking else { return }
        await prepareMaterialsIfNeeded(force: true)
        resumeAfterWake()
    }

    private var initialRun = false
    private var initialMaterial: MaterialCheck?
    var canConfigureLocalUpdate: Bool { materialUpdater?.approval() != nil }
    var canEnableLocalUpdate: Bool { sources.usesWeChat && canConfigureLocalUpdate }
    var needsPublisherConfirmation: Bool {
        updatesWeChatLocally && materialUpdater?.approval() != defaults.string(forKey: Self.publisherKey)
    }

    @Published private(set) var enabled: Bool
    @Published private(set) var wakeError = ""
    @Published private(set) var backgroundRegistered = false
    @Published private(set) var minuteOfDay: Int
    @Published private(set) var sources: Sources
    let allowsChatSources: Bool
    var supportsBackgroundLaunch: Bool { launchAgent != nil }
    private let launchAgent: WeChatJournalLaunchAgent?
    private var registration: Task<Void, Never>?
    private var registrationRevision = 0
    private let defaults: UserDefaults
    private let store: WeChatJournalStore
    private let refreshFeishu: @MainActor (String) async -> JournalSourceResult
    private let readCalendar: @MainActor (Date, DiaryCalendarChoice) async throws -> [JournalCalendarPlan]
    private let now: () -> Date
    private let calendar: Calendar
    private let dateParser: DateFormatter
    private let settingsKey: String
    private let timeKey: String
    private static let sourcesKey = JournalModelAccess.sourcesKey
    private let reviewInterval: TimeInterval = 6 * 60 * 60
    private var progress: Progress?
    private var started = false
    private var worker: Task<Void, Never>?
    private var processingDay = false
    private let clearAlert: @MainActor (String) -> Void
    private let notify: @MainActor (String, String) async -> JournalMorning.Delivery
    private var reviewing = false
    private var checkingPermission = false
    @Published private(set) var notificationsAllowed: Bool?
    var hasMorningReview: Bool { allowsChatSources && JournalMorning.wakes(start: minuteOfDay).count > 1 }

    private func checkFeishuIfDue() {
        guard enabled, sources.usesFeishu, maintenance == nil, now() >= nextMaintenance else { return }
        nextMaintenance = now().addingTimeInterval(900)
        maintenance = Task { [weak self] in
            guard let self else { return }
            defer { self.maintenance = nil }
            guard !Task.isCancelled, self.enabled, self.sources.usesFeishu else { return }
            await self.maintainFeishu()
        }
    }

    func prepareMorningAlerts() {
        checkFeishuIfDue()
        guard enabled, supportsBackgroundLaunch, hasMorningReview, NSApp?.isActive == true,
              !checkingPermission, notificationsAllowed != true else { return }
        checkingPermission = true
        Task {
            defer { checkingPermission = false }
            notificationsAllowed = await JournalAlerts.shared.prepare()
        }
    }

    init(defaults: UserDefaults, store: WeChatJournalStore,
         launchAgent: WeChatJournalLaunchAgent? = nil, now: @escaping () -> Date = { .now },
         localJournalSourcesEnabled: Bool = WorkspaceConfiguration.current.localJournalSourcesEnabled,
         materialUpdater: JournalMaterialUpdater? = nil,
         maintainFeishu: @escaping @MainActor () async -> Void = {},
         readCalendar: @escaping @MainActor (Date, DiaryCalendarChoice) async throws -> [JournalCalendarPlan] = { date, choice in
             let reader = try await FeishuCalendarReader(api: FeishuConnection.shared.authorizedAPI())
             return try await reader.plans(date, choice: choice)
         },
         clearAlert: @escaping @MainActor (String) -> Void = { _ in },
         notify: @escaping @MainActor (String, String) async -> JournalMorning.Delivery = { _, _ in .unavailable },
         refreshFeishu: (@MainActor (String) async -> Bool)? = nil) {
        allowsChatSources = localJournalSourcesEnabled
        self.materialUpdater = localJournalSourcesEnabled ? materialUpdater : nil
        self.maintainFeishu = maintainFeishu
        self.clearAlert = clearAlert
        self.notify = notify
        self.readCalendar = readCalendar
        self.defaults = defaults
        self.store = store
        self.now = now
        // The current launchd label/helper belongs to the personal app only.
        self.launchAgent = localJournalSourcesEnabled ? launchAgent : nil
        self.refreshFeishu = { day in
            if let refreshFeishu { return await refreshFeishu(day) ? .ready : .needsSource }
            guard let documents = store.documents, !Task.isCancelled else { return .needsSource }
            let value = defaults.string(forKey: Self.documentKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            do {
                try await documents.refreshFeishu(day: day, document: value.isEmpty ? nil : URL(string: value))
                return .ready
            } catch FeishuOAuth.Failure.authorization { return .needsLogin }
            catch is JournalAnalysisFailure { return .needsAnalysis }
            catch { return documents.unsavedDays.contains(day) ? .needsSave : .needsSource }
        }
        // A local-only build cannot inherit an enabled connector, consume its
        // retry backlog or overwrite the personal schedule when the user opts in.
        settingsKey = localJournalSourcesEnabled ? "journal.wechat.dailySchedule.v1" : "journal.local.dailySchedule.v1"
        timeKey = localJournalSourcesEnabled ? "journal.daily.startMinute" : "journal.local.startMinute"
        let stored = defaults.object(forKey: timeKey) as? Int
        let fresh = defaults.data(forKey: settingsKey) == nil && localJournalSourcesEnabled
        minuteOfDay = stored.flatMap { (0..<1440).contains($0) ? $0 : nil } ?? (fresh ? 30 : WeChatJournalLaunchAgent.defaultMinuteOfDay)
        // Old schedules only accessed Feishu when a document was configured.
        if localJournalSourcesEnabled {
            let hasDocument = defaults.string(forKey: Self.documentKey)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let saved = defaults.string(forKey: Self.sourcesKey).flatMap(Sources.init(rawValue:))
            // New users can start immediately without a chat provider. Never
            // reinterpret an existing plan (including pre-picker schedules).
            let localFirst = fresh && defaults.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey)
            sources = saved ?? (localFirst ? .local : (hasDocument ? .both : .wechat))
        } else {
            sources = .local
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = localJournalSourcesEnabled ? WeChatJournalStore.timeZone : .current
        self.calendar = calendar
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = calendar
        parser.timeZone = calendar.timeZone
        parser.dateFormat = "yyyy-MM-dd"
        dateParser = parser
        progress = defaults.data(forKey: settingsKey).flatMap { try? JSONDecoder().decode(Progress.self, from: $0) }
        enabled = progress != nil
        if self.materialUpdater != nil, defaults.string(forKey: Self.publisherKey) != nil {
            updatesWeChatLocally = true
            materialStatus = progress?.material?.label ?? ""
        }
        if enabled && sources != .local && defaults.string(forKey: Self.sourcesKey) == nil {
            defaults.set(sources.rawValue, forKey: Self.sourcesKey)
        }
        // Earlier versions advanced past days outside an old snapshot without leaving a retry.
        if var prior = progress, prior.checksSourceCoverage != true {
            prior.nextDay = prior.firstDay
            prior.checksSourceCoverage = true
            save(prior)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        if defaults.string(forKey: DiarySettings.firstDay) == nil {
            defaults.set(dateParser.string(from: day(before: now())), forKey: DiarySettings.firstDay)
        }
        if enabled && sources.usesWeChat { store.documents?.importWeChat(store.entries) }
        // Old versions had no per-day status. Check outstanding dates on upgrade.
        if var state = progress, let documents = store.documents {
            let current = now()
            for date in state.pending.keys where documents.days[dateParser.string(from: date)]?.generation == nil {
                state.pending[date] = min(state.pending[date] ?? current, current)
            }
            if let key = state.morningReview?.day { clearResolvedReview(key, in: &state) }
            save(state)
        }
        startWorkerIfNeeded()
        refreshBackgroundLaunch()
    }

    func refreshBackgroundLaunch() {
        wakeError = ""
        backgroundRegistered = false
        guard let launchAgent else { return }
        let previous = registration
        let desired = enabled
        let minute = minuteOfDay
        let prepare = updatesWeChatLocally && sources.usesWeChat
        registrationRevision += 1
        let revision = registrationRevision
        registration = Task {
            await previous?.value
            guard revision == registrationRevision else { return }
            do {
                try await launchAgent.reconcile(enabled: desired, minuteOfDay: minute, prepare: prepare)
                guard revision == registrationRevision else { return }
                backgroundRegistered = desired && enabled
            } catch {
                guard revision == registrationRevision else { return }
                wakeError = desired ? "后台启动未启用。" + error.localizedDescription
                                    : "后台启动未能取消。" + error.localizedDescription
            }
            if revision == registrationRevision { registration = nil }
        }
    }

    var runTime: Date {
        Calendar.current.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: now()) ?? now()
    }

    func setRunTime(_ time: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        guard let hour = parts.hour, let minute = parts.minute else { return }
        setStartMinute(hour * 60 + minute)
    }

    func setStartMinute(_ minute: Int) {
        guard (0..<1440).contains(minute), minuteOfDay != minute else { return }
        minuteOfDay = minute
        defaults.set(minute, forKey: timeKey)
        if !processingDay {
            worker?.cancel()
            worker = nil
            startWorkerIfNeeded()
        }
        if enabled { refreshBackgroundLaunch(); prepareMorningAlerts() }
    }

    func setSources(_ selection: Sources) {
        guard allowsChatSources, sources != selection else { return }
        let localChanged = (selection == .local) != (sources == .local)
        revokeJournalAccess()
        defaults.set(selection.rawValue, forKey: Self.sourcesKey)
        sources = selection
        nextMaintenance = .distantPast
        if !selection.usesFeishu { maintenance?.cancel() }
        if localChanged, defaults === UserDefaults.standard {
            DiaryCalendarCoordinator.shared.journalSourcesDidChange()
        }
        // Pausing WeChat keeps the approved source. Only disconnecting or
        // replacing that source revokes the publisher and folder bookmark.
        if enabled { refreshBackgroundLaunch() }
        guard var state = progress else { return }
        // Keep the backlog, but re-evaluate pending days and yesterday with the
        // new selection. lastDueDay still gates them on the configured start time.
        let current = now()
        let yesterday = day(before: calendar.startOfDay(for: current))
        state.session = UUID()
        state.feishuChecked = nil
        state.wechatChecked = nil
        state.pending = state.pending.mapValues { _ in current }
        if yesterday >= state.firstDay && yesterday < state.nextDay {
            state.pending[yesterday] = current
        }
        save(state)
        worker?.cancel()
        worker = nil
        startWorkerIfNeeded()
    }

    /// Called only after both app creation and user consent succeed. In
    /// particular, a migration must not reset the schedule's day cursor.
    func includeFeishu() {
        guard allowsChatSources else { return }
        if !enabled {
            setSources(.feishu)
            setEnabled(true)
        } else if sources == .local {
            setSources(.feishu)
        } else if sources == .wechat {
            setSources(.both)
        }
    }

    func excludeFeishu() {
        guard enabled && sources.usesFeishu else { return }
        if sources == .both { setSources(.wechat) }
        else { setEnabled(false) }
    }

    func includeWeChat() {
        guard allowsChatSources else { return }
        if !enabled {
            setSources(.wechat)
            setEnabled(true)
        } else if sources == .local {
            setSources(.wechat)
        } else if sources == .feishu {
            setSources(.both)
        }
    }

    var suggestedWeChatTime: Date {
        guard !enabled, defaults.object(forKey: timeKey) == nil else { return runTime }
        return Calendar.current.date(bySettingHour: 0, minute: 30, second: 0, of: now()) ?? runTime
    }

    /// Called once after the local check and user confirmation. Do not rewind
    /// older dates or overwrite the other channel's schedule on reconnect.
    func connectWeChat(_ binding: WeChatSubscription, time: Date, startIfDisabled: Bool = true) throws {
        guard allowsChatSources else { throw WeChatSubscription.Issue.disabled }
        if let prior = try? WeChatSubscription.load(from: defaults), prior.refersToSameSource(as: binding) {
            try binding.processing(onDevice: prior.localOnly).commit(to: defaults)
            if !startIfDisabled || (enabled && sources.usesWeChat) { return }
        } else {
            try binding.commit(to: defaults)
            disablePublisher()
            if sources.usesWeChat { revokeJournalAccess() }
        }
        // A preview may connect an additional channel while a previous plan
        // is active. Apply that selection only when the user saves the plan.
        if !startIfDisabled && (!enabled || !sources.usesWeChat) { return }
        if !enabled { setRunTime(time) }
        let replacing = enabled && sources.usesWeChat
        includeWeChat()
        guard replacing, var state = progress else { return }
        let current = now()
        let yesterday = day(before: calendar.startOfDay(for: current))
        state.session = UUID()
        state.wechatChecked = nil
        if yesterday >= state.firstDay, yesterday < state.nextDay { state.pending[yesterday] = current }
        save(state)
        worker?.cancel()
        worker = nil
        startWorkerIfNeeded()
    }

    func journalRequest(for config: CaptureModelConfig) -> JournalModelAccess.Grant {
        let yesterday = day(before: calendar.startOfDay(for: now()))
        return .init(config: config, sources: sources.rawValue, firstDay: dateParser.string(from: yesterday))
    }

    func authorizeJournal(_ request: JournalModelAccess.Grant) throws {
        guard enabled else { throw CaptureModelService.Failure.changed }
        try storeAuthorization(request)
    }

    private func storeAuthorization(_ request: JournalModelAccess.Grant) throws {
        guard request.matches(CaptureModelPreferences.activeConfig(in: defaults), selection: sources.rawValue)
        else { throw CaptureModelService.Failure.changed }
        let data = try JSONEncoder().encode(request)
        if sources.usesWeChat, let binding = try WeChatSubscription.load(from: defaults), binding.localOnly {
            // Only this explicit confirmation may release the source lock for
            // new events. Old local-only events keep their evidence flags.
            try binding.processing(onDevice: false).commit(to: defaults)
        }
        defaults.set(data, forKey: JournalModelAccess.key)
    }

    func revokeJournalAccess() {
        guard allowsChatSources else { return }
        defaults.removeObject(forKey: JournalModelAccess.key)
    }

    func disconnectWeChat() {
        disablePublisher()
        WeChatSubscription.clear(from: defaults)
        excludeWeChat()
    }

    func excludeWeChat() {
        guard enabled && sources.usesWeChat else { return }
        if sources == .both { setSources(.feishu) }
        else { setEnabled(false) }
    }

    // Commit source, API scope and schedule before the first read. A daytime
    // setup can run yesterday now without moving the daily start time.
    func enableAndRunYesterday(grant: JournalModelAccess.Grant?) async throws -> Bool {
        guard !enabled, !initialRun, !processingDay, !preparing else { throw IdeaSortFailure("日记正在准备中。") }
        if let grant { try storeAuthorization(grant) }
        else { revokeJournalAccess() }
        initialRun = true
        defer {
            initialRun = false
            initialMaterial = nil
            startWorkerIfNeeded()
        }
        setEnabled(true)
        let target = day(before: calendar.startOfDay(for: now()))
        let session = progress?.session
        await prepareMaterialsIfNeeded(force: true)
        guard progress?.session == session, enabled else { throw CancellationError() }
        return await processNextDay(prefer: target, trial: true)
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        if value {
            defaults.set(minuteOfDay, forKey: timeKey)
            if allowsChatSources { defaults.set(sources.rawValue, forKey: Self.sourcesKey) }
            let current = now()
            let yesterday = day(before: calendar.startOfDay(for: current))
            save(Progress(session: UUID(), firstDay: yesterday, nextDay: yesterday, pending: [:],
                          reviewDay: yesterday, nextReviewAt: current.addingTimeInterval(reviewInterval), checksSourceCoverage: true))
            startWorkerIfNeeded()
            prepareMorningAlerts()
        } else {
            worker?.cancel()
            worker = nil
            maintenance?.cancel()
            nextMaintenance = .distantPast
            revokeJournalAccess()
            progress = nil
            defaults.removeObject(forKey: settingsKey)
        }
        refreshBackgroundLaunch()
    }

    /// Called only after new messages have been written to the dated local source files.
    func sourceDidChange(days: Set<String>) {
        guard sources.usesWeChat, var state = progress else { return }
        let current = now()
        let today = calendar.startOfDay(for: current)
        let previous = state.pending
        for key in days {
            guard let date = dateParser.date(from: key), dateParser.string(from: date) == key,
                  state.firstDay <= date, date < today else { continue }
            state.wechatChecked?.removeValue(forKey: key)
            // Coalesce a burst of scrolling without postponing an already queued refresh.
            if let queued = state.pending[date], queued > current, queued <= current.addingTimeInterval(120) { continue }
            state.pending[date] = current.addingTimeInterval(120)
        }
        if state.pending != previous || state.wechatChecked != progress?.wechatChecked { save(state) }
    }

    func exportFolderDidChange() {
        disablePublisher()
        guard sources.usesWeChat, var state = progress else { return }
        revokeJournalAccess()
        state.session = UUID()
        state.feishuChecked = nil
        state.wechatChecked = nil
        state.nextDay = state.firstDay
        save(state)
    }

    func resumeAfterWake() {
        guard started, enabled, !processingDay, !preparing, !initialRun else { return }
        worker?.cancel()
        worker = nil
        startWorkerIfNeeded()
    }

    func retryDate(for day: String) -> Date? {
        guard let date = dateParser.date(from: day) else { return nil }
        return progress?.pending[date]
    }

    private func startWorkerIfNeeded() {
        guard started, enabled, worker == nil, !initialRun else { return }
        worker = Task {
            while !Task.isCancelled {
                await processWorkerTick()
                let current = now()
                let nextWake = Calendar.current.nextDate(after: current, matching: wakeTime, matchingPolicy: .nextTime)
                let due = lastDueDay(at: current)
                let retry = progress?.pending.filter { $0.key <= due }.values.min()?.timeIntervalSince(current) ?? 120
                let backlog = progress.map { $0.nextDay <= due } ?? false
                let reviewDelay = nextCheckpoint(after: current)?.timeIntervalSince(current) ?? 120
                let preparationDelay = nextMaterialWake(after: current)?.timeIntervalSince(current) ?? 120
                let delay = min(max(0.2, preparationDelay), max(0.2, reviewDelay), max(0.2, nextWake?.timeIntervalSince(current) ?? 120),
                                store.isWorking ? 10 : (backlog ? 2 : min(120, max(2, retry))))
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
        }
    }

    private func nextCheckpoint(after date: Date) -> Date? {
        guard allowsChatSources else { return nil }
        let start = calendar.startOfDay(for: date)
        return JournalMorning.checkpoints.lazy.map { start.addingTimeInterval(Double($0 * 60)) }
            .first { $0 > date }
    }

    // Check saved status, never count entries: an empty day can be complete.
    private func missingSources(_ key: String) -> [String] {
        guard let documents = store.documents else { return ["日记"] }
        if documents.unsavedDays.contains(key) { return ["日记保存"] }
        guard let page = documents.days[key], let status = page.generation else { return ["日记"] }
        var result = [String]()
        if sources.usesWeChat && (status.waitingForWeChat || missingMaterial(key, progress?.material)) { result.append("微信") }
        let chatMissing = sources.usesFeishu && (status.waitingForFeishu || page.coverage["飞书"]?.hasPrefix("读取未完成") == true)
        let calendarMissing = sources != .local && status.waitingForFeishuCalendar == true
            && DiaryCalendarChoice.saved(defaults)?.provider == .feishu
        if status.requiresFeishuLogin == true && (chatMissing || calendarMissing) {
            result.append("飞书（需重新授权）")
        } else {
            if chatMissing { result.append("飞书") }
            if calendarMissing { result.append("飞书日历") }
        }
        if status.waitingForLocal == true { result.append("本机记录") }
        return result
    }

    // A retry can succeed after the final checkpoint, including on a previous
    // app version. Clear only that day's warning and keep the checkpoint cursor.
    private func clearResolvedReview(_ key: String, in state: inout Progress) {
        guard let review = state.morningReview, review.day == key, !review.missing.isEmpty,
              let date = dateParser.date(from: key), state.pending[date] == nil,
              missingSources(key).isEmpty else { return }
        if review.notification == .sent { clearAlert(key) }
        state.morningReview = .init(day: key, minute: review.minute, missing: [], notification: nil)
    }

    // Run on the existing serialized worker. Sleep/restart coalesces missed
    // checkpoints into one; only the regular queue can read sources or call AI.
    func processWorkerTick() async {
        guard enabled, !initialRun, !reviewing, !processingDay, !preparing, !store.isWorking, !Task.isCancelled else { return }
        checkFeishuIfDue()
        await prepareMaterialsIfNeeded()
        guard !reviewing, !processingDay, !store.isWorking, !Task.isCancelled, var state = progress else { return }
        let current = now()
        let today = calendar.startOfDay(for: current)
        let target = day(before: today)
        let key = dateParser.string(from: target)
        let minute = Int(current.timeIntervalSince(today)) / 60
        let prior = state.morningReview
        // Permission can be granted after a background wake. Recheck the current
        // sources before sending, never replay yesterday's stale warning.
        let newlyAuthorized = prior?.notification == .unavailable && notificationsAllowed == true
        guard allowsChatSources, target >= state.firstDay,
              let checkpoint = JournalMorning.checkpoints.last(where: { $0 <= minute }),
              prior?.day != key || (prior?.minute ?? 0) < checkpoint || newlyAuthorized,
              lastDueDay(at: today.addingTimeInterval(Double(checkpoint * 60 - 1))) == target else {
            await processNextDay()
            return
        }
        reviewing = true
        defer { reviewing = false }
        // Repair an orphaned failure without resetting a live retry's backoff
        // or an import's debounce. The cursor handles first-time generation.
        if state.nextDay > target, !missingSources(key).isEmpty,
           state.pending[target].map({ $0 > current.addingTimeInterval(15 * 60) }) ?? true {
            state.pending[target] = current
            save(state)
        }
        await processNextDay(prefer: target)
        guard !Task.isCancelled, let latest = progress, latest.session == state.session,
              latest.nextDay > target, calendar.isDate(now(), inSameDayAs: today) else { return }
        let missing = missingSources(key)
        var delivery: JournalMorning.Delivery?
        if checkpoint == JournalMorning.deadline, !missing.isEmpty {
            delivery = await notify(key, JournalMorning.message(day: key, missing: missing, retry: latest.pending[target]))
        }
        guard !Task.isCancelled, var updated = progress, updated.session == state.session else { return }
        if delivery == .unavailable && !checkingPermission { notificationsAllowed = false }
        updated.morningReview = .init(day: key, minute: checkpoint, missing: missing, notification: delivery)
        save(updated)
    }

    private func lastDueDay(at current: Date) -> Date {
        let lastWake = Calendar.current.nextDate(after: current.addingTimeInterval(0.001), matching: wakeTime,
                                                 matchingPolicy: .nextTime, direction: .backward) ?? current
        return day(before: calendar.startOfDay(for: lastWake))
    }

    @discardableResult
    func processNextDay(prefer preferred: Date? = nil, trial: Bool = false) async -> Bool {
        guard var state = progress, !processingDay, !store.isWorking, !Task.isCancelled else { return false }
        let current = now()
        let yesterday = trial ? day(before: calendar.startOfDay(for: current)) : lastDueDay(at: current)
        if state.nextReviewAt <= current {
            // Revisit yesterday and rotate through earlier days in case an exported source was replaced.
            if state.nextDay > yesterday, yesterday >= state.firstDay, state.pending[yesterday] == nil {
                state.pending[yesterday] = current
            }
            if state.reviewDay < min(state.nextDay, yesterday) {
                if state.pending[state.reviewDay] == nil { state.pending[state.reviewDay] = current }
                let following = day(after: state.reviewDay)
                state.reviewDay = following >= yesterday ? state.firstDay : following
            }
            state.nextReviewAt = current.addingTimeInterval(reviewInterval)
            save(state)
        }
        let next: Date
        if state.nextDay < yesterday, allowsChatSources {
            // Catch up after several days asleep without putting the most recent
            // diary behind every missed export. Keep the earlier dates queued.
            var cursor = state.nextDay
            while cursor < yesterday {
                if state.pending[cursor] == nil { state.pending[cursor] = current }
                cursor = day(after: cursor)
            }
            state.nextDay = yesterday
            save(state)
            next = yesterday
        } else if state.nextDay <= yesterday {
            next = state.nextDay
        } else if let preferred, preferred <= yesterday, let retry = state.pending[preferred], retry <= current {
            next = preferred
        } else if let queued = state.pending.filter({ $0.key <= yesterday && $0.value <= current })
            .min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            next = queued.key
        } else { return false }

        processingDay = true
        defer { processingDay = false }
        let key = dateParser.string(from: next)
        let grant = sources == .local ? nil : JournalModelAccess.active(in: defaults)
        let id = grant.flatMap { $0.firstDay <= key ? $0.id.uuidString : nil }
        if let id, state.journalGrants?[key] == nil {
            // A pre-upgrade failure has no compatible consent. Finish it locally.
            let previous = store.documents?.days[key]?.generation
            let legacy = previous?.wechatStage == .analysis || previous?.feishuStage == .analysis
            if state.journalGrants == nil { state.journalGrants = [:] }
            state.journalGrants?[key] = legacy ? "" : id
            save(state)
        }
        let pinned = state.journalGrants?[key] == id ? id : nil
        return await CaptureModelService.$unattended.withValue(true) {
            await JournalModelAccess.$runningGrant.withValue(pinned ?? "") {
                await WorkspaceIntelligence.$pinned.withValue(AIContentService.selected(journal: true, in: defaults)) {
                    await runScheduledDay(next, key: key, current: current, state: state)
                }
            }
        }
    }

    private struct CalendarUnavailable: Error {
        let reason: JournalSourceResult
    }

    private func importActivities(_ date: Date, session: UUID, calendarPlans: Bool = true) async throws {
        guard let documents = store.documents else { throw CocoaError(.fileReadUnknown) }
        let selected = Set(defaults.stringArray(forKey: DiarySettings.calendarIDs) ?? [])
        let activities = DiarySettings.enabled(defaults)
        guard !activities.isEmpty else { return }
        let choice = DiaryCalendarChoice.saved(defaults)
        // A synced or previously selected Feishu calendar must not initiate
        // network access or replace previously recorded plans in local mode.
        let canReadPlans = calendarPlans && (sources != .local || choice?.provider != .feishu)
        var plans = [JournalCalendarPlan]()
        var unavailable: CalendarUnavailable?
        if canReadPlans && activities.contains(.calendar) {
            if let choice, choice.provider == .feishu {
                do { plans = try await readCalendar(date, choice) }
                catch is CancellationError { throw CancellationError() }
                catch FeishuOAuth.Failure.authorization { unavailable = .init(reason: .needsLogin) }
                catch { unavailable = .init(reason: .needsSource) }
            } else {
                plans = await JournalCalendarReader.plans(day: date, selected: selected)
            }
        }
        try await documents.importLocalTimeline(day: dateParser.string(from: date), enabled: activities, plans: plans,
                                                replaceCalendar: unavailable == nil && canReadPlans && choice != nil &&
                                                   (choice?.provider == .feishu || (JournalCalendarReader.authorized && !selected.isEmpty))) {
            self.progress?.session == session && activities == DiarySettings.enabled(self.defaults)
                && choice == DiaryCalendarChoice.saved(self.defaults)
                && selected == Set(self.defaults.stringArray(forKey: DiarySettings.calendarIDs) ?? [])
                && (plans.isEmpty || choice?.provider == .feishu || JournalCalendarReader.authorized)
        }
        // A failed calendar read is not an empty calendar. Keep saved plans
        // and persist all local captures before reporting the calendar retry.
        if let unavailable { throw unavailable }
    }

    // Does not re-run chat exports, spend model credits or advance the scheduled day.
    func supplementYesterday() async throws -> Int {
        guard let state = progress, let documents = store.documents else { throw CancellationError() }
        let date = day(before: now())
        let key = dateParser.string(from: date)
        let before = documents.days[key]?.seenEvidence.count ?? 0
        do { try await importActivities(date, session: state.session) }
        catch is CalendarUnavailable { throw IdeaSortFailure("本机记录已核对，飞书日历暂未补全。") }
        return (documents.days[key]?.seenEvidence.count ?? 0) - before
    }

    func supplementDelayedCaptures() async {
        guard let state = progress else { return }
        let date = day(before: now())
        let key = dateParser.string(from: date)
        guard date >= state.firstDay, dateParser.string(from: lastDueDay(at: now())) >= key,
              store.documents?.days[key]?.generation != nil || processingDay else { return }
        try? await importActivities(date, session: state.session, calendarPlans: false)
    }

    private func runScheduledDay(_ next: Date, key: String, current: Date, state: Progress) async -> Bool {
        let pendingBeforeRead = state.pending[next]
        // Preserve a completed channel while its sibling is retrying. A dated
        // export change explicitly invalidates the corresponding WeChat check.
        let selection = sources
        func fresh(_ check: Date?) -> Bool {
            check.map { current >= $0 && current.timeIntervalSince($0) < reviewInterval } == true
        }
        let prior = store.documents?.days[key]?.generation
        let reuseFeishu = fresh(state.feishuChecked?[key]) && prior?.waitingForFeishu == false
        let reuseWeChat = fresh(state.wechatChecked?[key]) && prior?.waitingForWeChat == false
        var localReady = true
        var calendarResult = JournalSourceResult.ready
        if selection == .local || (store.documents?.localRecords != nil &&
            key >= (defaults.string(forKey: DiarySettings.firstDay) ?? key)) {
            do { try await importActivities(next, session: state.session) }
            catch let unavailable as CalendarUnavailable { calendarResult = unavailable.reason }
            catch { localReady = false }
        }
        guard !Task.isCancelled, progress?.session == state.session else { return false }
        async let feishu = selection.usesFeishu && !reuseFeishu ? refreshFeishu(key) : JournalSourceResult.ready
        var publicationPending = missingMaterial(key, state.material)
        // An authorized external publisher can finish during local backoff.
        if publicationPending, let updater = materialUpdater, var receipt = state.material, receipt.day == key,
           receipt.pin == updater.approval(), await updater.hasVerifiedExport(next, receipt.pin),
           var revised = progress, revised.session == state.session, !Task.isCancelled {
            receipt.externallyVerified = true
            revised.material = receipt
            materialStatus = receipt.label
            save(revised)
            publicationPending = false
        }
        var wechat: JournalSourceResult = .ready
        if publicationPending { wechat = .needsSource }
        else if selection.usesWeChat && !reuseWeChat {
            let pin = updatesWeChatLocally && state.material?.day == key ? state.material?.pin : nil
            wechat = await JournalMaterialUpdater.$scheduledPublisher.withValue(pin) {
                await store.generate(for: next, now: current)
            }
            // A dated-folder subscription can miss a whole day if the Mac was
            // off. Only backfill missing material since this user opted in.
            if wechat == .needsSource, updatesWeChatLocally, !Task.isCancelled,
               progress?.session == state.session,
               let since = state.materialStart, next >= since,
               next < day(before: calendar.startOfDay(for: current)),
               next >= calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: current))!,
               let binding = try? WeChatSubscription.load(from: defaults), !binding.published,
               let updater = materialUpdater, let pin = defaults.string(forKey: Self.publisherKey),
               updater.approval() == pin, (try? await updater.collect(next, pin)) != nil,
               !Task.isCancelled, progress?.session == state.session, updater.approval() == pin {
                wechat = await store.generate(for: next, now: current)
            }
        }
        let latest = selection.usesWeChat && !publicationPending && !reuseWeChat ? store.lastSourceDate : nil
        var feishuResult = await feishu
        guard !Task.isCancelled, progress?.session == state.session else { return false }
        // Wait for both sources. Do not resend an excluded channel or include
        // another day's text, even if the user changes settings mid-run.
        if selection != .local, let documents = store.documents {
            let groups = documents.days[key]?.items.filter { item in
                item.needsDigestSentence && item.evidence.allSatisfy { e in
                    (e.source == .wechat && selection.usesWeChat) || (e.source == .feishu && selection.usesFeishu)
                }
            } ?? []
            if !groups.isEmpty {
                do {
                    let text = try await JournalEventWriter.combine(groups)
                    guard !Task.isCancelled, progress?.session == state.session else { return false }
                    documents.update(key) { $0.applyDigestSentences(text, originals: groups) }
                } catch {
                    for source in Set(groups.flatMap(\.evidence).map(\.source)) {
                        if source == .wechat && wechat == .ready { wechat = .needsAnalysis }
                        if source == .feishu && feishuResult == .ready { feishuResult = .needsAnalysis }
                    }
                }
            }
        }
        guard !Task.isCancelled, var updated = progress, updated.session == state.session else { return false }
        let saved = store.documents?.recordRun(day: key, wechat: wechat, feishu: feishuResult,
                                               latest: latest, localReady: localReady, calendar: calendarResult) ?? true
        let success = wechat == .ready && feishuResult == .ready && calendarResult == .ready && localReady && saved
        // Calendar-only failures should not keep fetching completed chats.
        if saved, !success, selection.usesFeishu, feishuResult == .ready,
           !reuseFeishu, store.documents?.days[key]?.coverage["飞书"] != nil {
            if updated.feishuChecked == nil { updated.feishuChecked = [:] }
            updated.feishuChecked?[key] = current
        } else if success || feishuResult != .ready || !saved {
            updated.feishuChecked?.removeValue(forKey: key)
        }
        if saved, !success, selection.usesWeChat, wechat == .ready, !reuseWeChat,
           updated.pending[next] == pendingBeforeRead {
            if updated.wechatChecked == nil { updated.wechatChecked = [:] }
            updated.wechatChecked?[key] = current
        } else if success || wechat != .ready || !saved {
            updated.wechatChecked?.removeValue(forKey: key)
        }
        if updated.nextDay == next { updated.nextDay = day(after: next) }
        if !success {
            if updated.pending[next] == pendingBeforeRead {
                updated.pending[next] = retryTime(after: now(), interval: 15 * 60)
            }
        } else if updated.pending[next] == pendingBeforeRead {
            updated.pending.removeValue(forKey: next)
        }
        if success { clearResolvedReview(key, in: &updated) }
        save(updated)
        return success
    }

    private func day(before date: Date) -> Date { calendar.date(byAdding: .day, value: -1, to: date)! }
    private func day(after date: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: date)! }

    private var wakeTime: DateComponents { DateComponents(hour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0) }

    private func save(_ value: Progress) {
        progress = value
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: settingsKey) }
    }
}

extension WeChatJournalSchedule {
    func rememberInitialUpdate(day: Date, pin: String, count: Int) {
        initialMaterial = .init(day: dateParser.string(from: day), pin: pin, count: count, retries: 0, retryAt: nil)
    }

    private func disablePublisher() {
        guard updatesWeChatLocally else { return }
        updatesWeChatLocally = false
        defaults.removeObject(forKey: Self.publisherKey)
        materialStatus = ""
        if var state = progress {
            state.material = nil
            state.materialStart = nil
            save(state)
        }
        JournalMaterialUpdater.forgetFolder(defaults)
        if enabled && sources.usesWeChat { refreshBackgroundLaunch() }
    }

    func setLocalUpdate(_ value: Bool) throws {
        if value {
            guard let pin = materialUpdater?.approval() else {
                throw JournalMaterialUpdater.Failure.changed
            }
            defaults.set(pin, forKey: Self.publisherKey)
            updatesWeChatLocally = true
            materialStatus = "将在本机核对昨日素材"
            if enabled && sources.usesWeChat { refreshBackgroundLaunch() }
        } else { disablePublisher() }
        // Invalidate the prior collection if approval changed while it ran.
        if var state = progress, sources.usesWeChat {
            state.session = UUID()
            state.material = nil
            state.materialStart = nil
            save(state)
            worker?.cancel()
            worker = nil
            startWorkerIfNeeded()
        }
    }

    private func missingMaterial(_ key: String, _ check: MaterialCheck?) -> Bool {
        updatesWeChatLocally && sources.usesWeChat && key == dateParser.string(from: day(before: now())) &&
            (check?.day != key || (check?.count == nil && check?.externallyVerified != true) || check?.pin != defaults.string(forKey: Self.publisherKey))
    }

    private func nextMaterialWake(after date: Date) -> Date? {
        guard updatesWeChatLocally, sources.usesWeChat else { return nil }
        let start = calendar.startOfDay(for: date)
        let first = start.addingTimeInterval(Double(60 * JournalMorning.materialMinute(start: minuteOfDay, now: date)))
        if date < first { return first }
        if let check = progress?.material, check.day == dateParser.string(from: day(before: start)),
           let retry = check.retryAt, retry > date { return retry }
        return day(after: first)
    }

    private func retryTime(after date: Date, interval: TimeInterval) -> Date {
        let deadline = calendar.startOfDay(for: date).addingTimeInterval(Double(JournalMorning.deadline * 60))
        let remaining = deadline.timeIntervalSince(date)
        if interval > 900, let checkpoint = nextCheckpoint(after: date),
           checkpoint < deadline, checkpoint.timeIntervalSince(date) < interval {
            return checkpoint
        }
        if remaining > 90 && remaining < interval {
            return date.addingTimeInterval(max(60, remaining / 2))
        }
        return date.addingTimeInterval(interval)
    }

    private func prepareMaterialsIfNeeded(force: Bool = false) async {
        guard enabled, updatesWeChatLocally, sources.usesWeChat, !preparing, !Task.isCancelled,
              let updater = materialUpdater, let state = progress,
              let pin = defaults.string(forKey: Self.publisherKey) else { return }
        let current = now()
        let today = calendar.startOfDay(for: current)
        let target = day(before: today)
        let first = JournalMorning.materialMinute(start: minuteOfDay, now: current)
        guard target >= state.firstDay, force || current >= today.addingTimeInterval(Double(first * 60)) else { return }
        let key = dateParser.string(from: target)
        let last = state.material.flatMap { $0.pin == pin && $0.day == key ? $0 : nil }
        if last?.count != nil || (!force && last?.failure != nil && (last?.retryAt ?? .distantPast) > current) { return }
        preparing = true
        defer { preparing = false }
        materialStatus = "正在本机更新微信素材…"
        let result: MaterialCheck
        do {
            guard pin == updater.approval() else { throw JournalMaterialUpdater.Failure.changed }
            let count: Int
            if let seed = initialMaterial, seed.day == key, seed.pin == pin, let messages = seed.count {
                count = messages
                initialMaterial = nil
            } else {
                count = try await updater.collect(target, pin)
            }
            guard pin == updater.approval() else { throw JournalMaterialUpdater.Failure.changed }
            result = .init(day: key, pin: pin, count: count, retries: 0, retryAt: nil)
        } catch is CancellationError { return }
        catch {
            let retries = (last?.retries ?? 0) + 1
            let backoff: TimeInterval = retries == 1 ? 60 : (retries <= 4 ? 900 : 3600)
            let date = retryTime(after: now(), interval: backoff)
            let failure = (error as? JournalMaterialUpdater.Failure) ?? .failed
            var verified = false
            if failure != .changed, pin == updater.approval() {
                verified = await updater.hasVerifiedExport(target, pin)
            }
            result = .init(day: key, pin: pin, count: nil, retries: retries, retryAt: date,
                           failure: failure, externallyVerified: verified)
        }
        guard !Task.isCancelled, var latest = progress, latest.session == state.session,
              updatesWeChatLocally, defaults.string(forKey: Self.publisherKey) == pin else { return }
        latest.material = result
        if latest.materialStart == nil { latest.materialStart = target }
        latest.wechatChecked?.removeValue(forKey: key)
        if latest.nextDay > target,
           result.count != nil || (result.externallyVerified == true && last?.externallyVerified != true) {
            // A local refresh must not trigger a second Feishu import for
            // a day whose chat and calendar already completed.
            if latest.pending[target] == nil, let page = store.documents?.days[key],
               page.generation?.incomplete == false, page.coverage["飞书"] != nil {
                if latest.feishuChecked == nil { latest.feishuChecked = [:] }
                latest.feishuChecked?[key] = now()
            }
            // Do not rewind the cursor or disturb an in-flight edit. Any new
            // evidence goes through the normal incremental, idempotent import.
            latest.pending[target] = now()
        }
        materialStatus = result.label
        save(latest)
    }
}
