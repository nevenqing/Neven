import EventKit
import Photos
import CoreLocation
import SwiftUI
import Combine

/// System visits only. No GPS tracking. A coarse map cell requires separate opt-in.
@MainActor
final class PhoneDiaryVisits: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = PhoneDiaryVisits()
    private let defaults = UserDefaults.standard
    private let sinceKey = "diary.visits.since"
    private let scopeKey = "diary.visits.syncScope"
    private weak var sync: CaptureFolderSync?
    private var observation: AnyCancellable?
    private var manager: CLLocationManager?
    private let mapKey = "diary.visits.mapSince"
    @Published private(set) var mapEnabled = UserDefaults.standard.object(forKey: "diary.visits.mapSince") != nil

    func setMapEnabled(_ value: Bool) {
        mapEnabled = enabled && value
        if mapEnabled { defaults.set(Date(), forKey: mapKey) }
        else { defaults.removeObject(forKey: mapKey) }
    }

    @Published private(set) var enabled = false
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var issue = ""

    func attach(_ sync: CaptureFolderSync) {
        self.sync = sync
        observation = sync.$folderName.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.restore() }
        }
        restore()
    }

    private func restore() {
        guard defaults.object(forKey: sinceKey) != nil else { return }
        guard let scope = sync?.diaryScope, scope == defaults.string(forKey: scopeKey) else {
            setEnabled(false)
            return
        }
        enabled = true
        configure()
    }

    private func configure() {
        if manager == nil {
            let service = CLLocationManager()
            manager = service
            service.delegate = self
        }
        if let manager { locationManagerDidChangeAuthorization(manager) }
    }

    func setEnabled(_ value: Bool) {
        issue = ""
        if value, let scope = sync?.diaryScope {
            enabled = true
            defaults.set(Date(), forKey: sinceKey)
            defaults.set(scope, forKey: scopeKey)
            configure()
            requestPermission()
        } else {
            enabled = false
            setMapEnabled(false)
            defaults.removeObject(forKey: sinceKey)
            defaults.removeObject(forKey: scopeKey)
            manager?.stopMonitoringVisits()
            manager?.delegate = nil
            manager = nil
        }
    }

    func requestPermission() {
        guard let manager, enabled else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        guard enabled else { return }
        if authorization == .authorizedAlways {
            manager.startMonitoringVisits()
            issue = ""
        } else {
            manager.stopMonitoringVisits()
        }
    }

    var status: String {
        if !enabled { return "未开启" }
        if authorization != .authorizedAlways { return "待授权" }
        return issue.isEmpty ? "已开启" : "需检查"
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard enabled else { return }
        issue = "暂时无法获取地点，请检查定位权限和后台 App 刷新。"
    }

    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        guard enabled, authorization == .authorizedAlways, let sync, let scope = sync.diaryScope,
              scope == defaults.string(forKey: scopeKey),
              let since = defaults.object(forKey: sinceKey) as? Date,
              visit.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(visit.coordinate),
              let fallback = CaptureBrowseCatalog.DiaryAddition.visit(arrival: visit.arrivalDate, departure: visit.departureDate,
                                                                    place: "", since: since),
              sync.browseCatalog?.diaryReceipts?.contains(fallback.id) != true,
              !sync.pendingDiary.contains(where: { $0.id == fallback.id }) else { return }
        let geocoder = CLGeocoder()
        let token = UIApplication.shared.beginBackgroundTask(withName: "Diary visit") {
            geocoder.cancelGeocode()
        }
        Task {
            defer { if token != .invalid { UIApplication.shared.endBackgroundTask(token) } }
            let point = CLLocation(latitude: visit.coordinate.latitude, longitude: visit.coordinate.longitude)
            let place = try? await geocoder.reverseGeocodeLocation(point).first
            guard enabled, self.manager?.authorizationStatus == .authorizedAlways, scope == sync.diaryScope,
                  since == defaults.object(forKey: sinceKey) as? Date else { return }
            // Skip street numbers and private addresses. Use a neighbourhood for uncertain fixes.
            let names = [visit.horizontalAccuracy <= 100 ? place?.areasOfInterest?.first : nil,
                         place?.subLocality, place?.locality, place?.administrativeArea]
            let label = names.compactMap { $0 }.first { !$0.isEmpty } ?? ""
            var cell: CaptureBrowseCatalog.DiaryVisit.Cell?
            if mapEnabled, let start = defaults.object(forKey: mapKey) as? Date,
               visit.arrivalDate >= start, visit.horizontalAccuracy <= 1000 {
                cell = .init(latitudeHundredths: Int((visit.coordinate.latitude * 100).rounded()),
                             longitudeHundredths: Int((visit.coordinate.longitude * 100).rounded()))
            }
            let entry = CaptureBrowseCatalog.DiaryAddition.visit(arrival: visit.arrivalDate, departure: visit.departureDate,
                                                                place: label, since: since, cell: cell) ?? fallback
            do {
                try sync.appendDiary(entry)
                issue = ""
                await sync.flushPendingChanges()
            } catch {
                issue = "地点摘要未保存，请检查同步状态和可用空间。"
            }
        }
    }
}

enum PhoneDiaryCalendar {
    static func entries(_ day: String, excluding existing: [DiaryBrowser.Line]) async -> [DiaryBrowser.Line] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let date = DiaryBrowser.date(day),
              let interval = DiaryBrowser.calendar.dateInterval(of: .day, for: date) else { return [] }
        let store = EKEventStore()
        let query = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        var seen = Set(existing.map { ($0.time ?? "") + $0.sentence.lowercased() })
        return store.events(matching: query).compactMap { event -> DiaryBrowser.Line? in
            guard event.status != .canceled,
                  event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true,
                  let start = event.startDate, start >= interval.start, start < interval.end,
                  let rawTitle = event.title else { return nil }
            let title = String(rawTitle.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(100))
            guard !title.isEmpty else { return nil }
            let m = DiaryActivity.minute(start)
            let time = event.isAllDay ? nil : String(format: "%02d:%02d", m / 60, m % 60)
            let text = "日历安排「" + title + "」"
            let key = (time ?? "") + text.lowercased()
            guard seen.insert(key).inserted else { return nil }
            let eventID = DiaryBrowser.Line.calendarKey(day: day, minute: event.isAllDay ? nil : m, title: title)
            return DiaryBrowser.Line(id: DiaryBrowser.Line.plannedID(eventID), time: time, section: "日程",
                                     sentence: text, sources: [DiaryActivity.calendar.rawValue], supplemental: false)
        }
    }
}

struct PhoneAutomaticDiary: View {
    @ObservedObject var sync: CaptureFolderSync

    var body: some View {
        List {
            Section {
                Text("在 Mac 版括号清单点头像 → 设置 → 自动日记，打开定时生成，选择时间和要使用的记录。")
                Text("让 Mac 到时保持唤醒并运行括号清单。生成后，在 iPhone「日记」查看前一天的内容。")
            } header: {
                Text("在 Mac 上开启")
            }
            Section {
                NavigationLink {
                    CaptureSyncSettings(sync: sync).phonePage
                } label: {
                    LabeledContent("iCloud 同步") { SettingStateLabel(sync.settingsStatus) }
                }.accessibilityIdentifier("phoneDiarySync")
                NavigationLink("查看连接器") { PhoneDiarySources(sync: sync) }
            } footer: {
                Text("同步只负责传递记录。生成时间和自动日记的开关在 Mac 上管理。")
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden).background(PhonePalette.canvas)
        .navigationTitle("自动日记").navigationBarTitleDisplayMode(.inline)
    }
}

struct PhoneDiarySources: View {
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject private var visits = PhoneDiaryVisits.shared
    @Environment(\.openURL) private var openURL

    @Environment(\.scenePhase) private var phase
    @AppStorage("diary.showLocalPhotos") private var photosEnabled = false
    @State private var permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var requesting = false

    @AppStorage("diary.showPhoneCalendar") private var calendarEnabled = false
    @State private var calendarAccess = EKEventStore.authorizationStatus(for: .event)
    @State private var askingCalendar = false

    @State private var expanded = false
    private var choice: DiaryCalendarChoice {
        sync.browseCatalog?.calendarChoice ?? .init(provider: calendarEnabled ? .apple : .off, changed: .distantPast)
    }

    private func requestCalendar() {
        guard calendarAccess != .fullAccess else { calendarEnabled = true; return }
        guard calendarAccess != .denied && calendarAccess != .restricted else { return }
        askingCalendar = true
        Task {
            _ = try? await EKEventStore().requestFullAccessToEvents()
            calendarAccess = EKEventStore.authorizationStatus(for: .event)
            calendarEnabled = calendarAccess == .fullAccess
            askingCalendar = false
        }
    }

    private var calendarSource: some View {
        Section {
            Picker(selection: Binding(get: { choice.provider }, set: { next in
                expanded = false
                sync.chooseCalendar(choice.choosing(next))
                if next == .apple { requestCalendar() }
            })) {
                ForEach(DiaryCalendarChoice.Provider.allCases, id: \.self) { provider in
                    #if BRACKET_PUBLIC_CN
                    if provider != .feishu { Text(provider.rawValue).tag(provider) }
                    #else
                    Text(provider.rawValue).tag(provider)
                    #endif
                }
            } label: { NevenActionIcon.calendar.label("日历", size: 22) }
                .pickerStyle(.menu).disabled(askingCalendar)
                .accessibilityIdentifier("phoneCalendarSource")
            if choice.provider == .feishu {
                DisclosureGroup("选择日历 · 已选 " + String(choice.ids.count), isExpanded: $expanded) {
                    ForEach(sync.browseCatalog?.calendarBooks ?? [.primary]) { book in
                        Toggle(book.name, isOn: Binding(get: { choice.ids.contains(book.id) }, set: { _ in
                            sync.chooseCalendar(choice.toggling(book.id))
                        })).disabled(choice.ids == [book.id])
                    }
                }
                if let issue = sync.browseCatalog?.calendarIssue { Text(issue).foregroundStyle(.secondary) }
            } else if choice.provider == .apple {
                if calendarAccess == .denied || calendarAccess == .restricted {
                    Button("打开系统设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                } else if !calendarEnabled || calendarAccess != .fullAccess {
                    Button("允许访问日历") { requestCalendar() }.disabled(askingCalendar)
                }
            }
        } header: {
            Text("日程来源")
        } footer: {
            switch choice.provider {
            case .feishu:
                Text(sync.folderName == nil ? "连接 Mac 后可显示飞书日历。" : "由 Mac 读取所选飞书日历，同步到「这一天」。日程仅表示计划。")
            case .apple:
                Text("显示本机日程和 Mac 同步的苹果日历安排，重复日程只显示一次。")
            case .off:
                #if BRACKET_PUBLIC_CN
                Text("已关闭日历，保留往日记录。")
                #else
                Text("可选苹果日历或飞书日历。关闭后保留往日记录。")
                #endif
            }
        }
    }

    private var authorized: Bool { permission == .authorized || permission == .limited }

    private var photos: some View {
        Section {
            Toggle(isOn: Binding(get: { photosEnabled && authorized }, set: { enabled in
                guard enabled else { photosEnabled = false; return }
                guard !authorized else { photosEnabled = true; return }
                requesting = true
                Task {
                    permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    photosEnabled = authorized
                    requesting = false
                }
            })) {
                NevenActionIcon.photo.label("照片", size: 22)
            }.disabled(requesting || permission == .denied || permission == .restricted)
            .accessibilityIdentifier("phonePhotosSource")
            if permission == .denied || permission == .restricted || permission == .limited {
                Text(permission == .limited ? "仅可查看你选择的照片" : "未获得照片访问权限")
                    .foregroundStyle(.secondary)
                Button("打开系统设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            }
        } header: {
            Text("iPhone")
        } footer: {
            Text("在「这一天」中按拍摄时间显示照片和截图。仅在此设备显示，不写入日记或发给 AI。")
        }
    }

    #if !BRACKET_PUBLIC_CN
    private var macSources: some View {
        Section {
            DisclosureGroup {
                Text("在 Mac 上连接飞书并授权读取。启用自动日记后，可以整理相关消息和日程。")
                    .font(.callout).foregroundStyle(.secondary)
            } label: { ChatSourceBrand.feishu.label(size: 22) }
            DisclosureGroup {
                Text("在 Mac 上选择已有的微信聊天来源，核对能读取的日期，再加入自动日记。")
                    .font(.callout).foregroundStyle(.secondary)
            } label: { ChatSourceBrand.wechat.label(size: 22) }
        } header: {
            Text("在 Mac 上设置")
        } footer: {
            Text("打开 Mac 版括号清单，点头像 → 设置 → 连接器。")
        }
    }
    #endif

    var body: some View {
        List {
            photos
            Section {
                Toggle(isOn: Binding(get: { visits.enabled }, set: visits.setEnabled)) {
                    NevenActionIcon.location.label("位置记录", size: 22)
                }.disabled(sync.folderName == nil && !visits.enabled)
                .accessibilityIdentifier("phoneVisitSource")
                if sync.folderName == nil {
                    NavigationLink("设置 iCloud 同步") { CaptureSyncSettings(sync: sync).phonePage }
                        .accessibilityIdentifier("phoneDiarySourcesConnect")
                }
                if visits.enabled {
                    if visits.authorization == .authorizedAlways {
                        NevenActionIcon.done.label("已开启，离开后由系统提供停留记录", size: 22)
                            .foregroundStyle(.green)
                    } else {
                        Text("需要「始终」允许定位，才能在后台收到停留记录。")
                        if visits.authorization == .authorizedWhenInUse || visits.authorization == .notDetermined {
                            Button("继续授权") { visits.requestPermission() }
                        }
                        Button("打开系统设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                    Toggle("足迹地图", isOn: Binding(get: { visits.mapEnabled }, set: visits.setMapEnabled))
                    if !visits.issue.isEmpty { Text(visits.issue).foregroundStyle(.orange) }
                    if let latest = recent {
                        LabeledContent("最近一次", value: latest)
                    }
                }
            } footer: {
                if sync.folderName == nil && !visits.enabled {
                    Text("记录停留地点需要先开启同步。")
                } else {
                    Text("记录开启后系统识别到的 10 分钟以上停留。通过苹果服务获取大致地名，默认只同步时间、时长与地名。不持续跟踪路线，系统可能延迟或漏报。关闭后保留已写入的日记。")
                    if visits.enabled {
                        Text("另开启「足迹地图」后，新的停留会随日记同步约 1 公里精度的位置。")
                        #if !BRACKET_PUBLIC_CN && !NEVEN_STANDALONE
                        Text("查看日记时，有足迹的日期会用大致位置和日期向 Apple 天气查询天气与日出日落，不发送日记内容。")
                        #endif
                    }
                }
            }
            calendarSource
            #if !BRACKET_PUBLIC_CN
            macSources
            #endif
        }
        .onChange(of: phase, initial: true) { _, value in
            if value == .active {
                permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                calendarAccess = EKEventStore.authorizationStatus(for: .event)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden).background(PhonePalette.canvas)
        .navigationTitle("连接器").navigationBarTitleDisplayMode(.inline)
    }

    private var recent: String? {
        let source = DiaryActivity.visit.rawValue
        var candidates = sync.pendingDiary.filter { $0.source == source }.map { ($0.day, $0.line) }
        for (day, rows) in sync.browseCatalog?.diary ?? [:] {
            candidates += rows.filter { $0.sources.contains(source) }.map { (day, $0) }
        }
        guard let latest = candidates.max(by: { ($0.0, $0.1.time ?? "") < ($1.0, $1.1.time ?? "") }) else { return nil }
        return [latest.0, latest.1.time ?? "", latest.1.sentence].joined(separator: " ")
    }
}
