import SwiftUI
import Photos
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct DiaryPhoto: Identifiable, Sendable, Equatable {
    let id: String
    let minute: Int
    var illustration: String? = nil
    var screenshot = false
    var time: String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    // A photo captured during a visit isn't proof of its GPS location.
    func stopID(in stops: [DiaryJourney.Stop]) -> UUID? {
        let candidates = stops.filter { $0.start <= minute && minute < $0.end }
        return candidates.count == 1 ? candidates.first?.id : nil
    }

    static func fetch(_ day: String) -> [DiaryPhoto] {
        guard let date = DiaryBrowser.date(day),
              let interval = DiaryBrowser.calendar.dateInterval(of: .day, for: date) else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", interval.start as NSDate, interval.end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var items = [DiaryPhoto]()
        assets.enumerateObjects { asset, _, _ in
            guard let time = asset.creationDate, !asset.isHidden else { return }
            items.append(.init(id: asset.localIdentifier, minute: DiaryActivity.minute(time),
                               screenshot: asset.mediaSubtypes.contains(.photoScreenshot)))
        }
        return items
    }
}

private final class PhotoChanges: NSObject, PHPhotoLibraryChangeObserver, ObservableObject {
    @MainActor @Published var revision = 0
    private var registered = false
    func observe(_ active: Bool) {
        guard active != registered else { return }
        registered = active
        if active { PHPhotoLibrary.shared().register(self) }
        else { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    }
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.revision += 1 }
    }
}

/// Off until separately enabled, even if screenshot capture already has access.
/// The only persisted field is the opt-in. Never write IDs or pixels to the diary.
struct DiaryPhotoAccess<Content: View>: View {
    let day: String
    @ViewBuilder let content: ([DiaryPhoto]) -> Content
    @AppStorage("diary.showLocalPhotos") private var enabled = false
    @Environment(\.scenePhase) private var phase
    @StateObject private var changes = PhotoChanges()
    @State private var loaded: (day: String, photos: [DiaryPhoto])?
    @State private var status: PHAuthorizationStatus = .notDetermined

    private var allowed: Bool { status == .authorized || status == .limited }
    var body: some View {
        content(enabled && allowed && loaded?.day == day ? (loaded?.photos ?? []) : [])
        .task(id: "\(day)-\(enabled)-\(phase == .active)-\(changes.revision)") {
            guard enabled, !day.isEmpty, phase == .active else { loaded = nil; return }
            status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard allowed else { loaded = nil; enabled = false; return }
            let key = day
            let result = await Task.detached(priority: .utility) { DiaryPhoto.fetch(key) }.value
            if !Task.isCancelled { loaded = (key, result) }
        }
        .onChange(of: enabled && allowed && !day.isEmpty, initial: true) { _, active in
            changes.observe(active)
        }
        .onAppear { changes.observe(enabled && allowed && !day.isEmpty) }
        .onDisappear { changes.observe(false) }
    }
}

#if os(macOS)
struct DiaryPhotoSettings: View {
    @AppStorage("diary.showLocalPhotos") private var enabled = false
    @State private var explaining = false
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if enabled { enabled = false }
                else { explaining = true }
            } label: {
                HStack {
                    NevenActionIcon.photo.label("本机照片")
                    Spacer()
                    Text(enabled ? "停止关联" : "关联").foregroundStyle(Color.accentColor)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).frame(minHeight: 32)
            if status == .denied || status == .restricted {
                Text("请在系统设置中允许访问照片。").font(.caption).foregroundStyle(.secondary)
            } else if enabled {
                Text(status == .limited ? "仅显示已选照片" : "仅在此 Mac 显示").font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("关联日记与照片", isPresented: $explaining, titleVisibility: .visible) {
            Button("继续") {
                Task {
                    status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    enabled = status == .authorized || status == .limited
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("打开日记时，按拍摄时间展示当天可访问的照片和截图。停留时段仅作参考，照片不会写入日记或发给 AI。可随时停止关联。")
        }
    }
}
#endif

struct DiaryPhotoStrip: View {
    let photos: [DiaryPhoto]
    var open: ((DiaryPhoto) -> Void)? = nil
    @State private var preview: DiaryPhoto?
    var body: some View {
        if !photos.isEmpty {
            let feature = photos.count == 1 && photos.first?.screenshot == false
            let height: CGFloat = feature ? 154 : 100
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(photos) { item in
                        Button {
                            if let open { open(item) } else { preview = item }
                        } label: {
                            DiaryPhotoImage(item: item, expanded: false)
                                .frame(width: feature ? 220 : (item.screenshot ? 76 : 136), height: height)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(item.time + " 的照片")
                    }
                }
            }.frame(height: height).scrollIndicators(.hidden)
            .sheet(item: $preview) { item in
                VStack {
                    HStack {
                        Text(item.time).monospacedDigit().foregroundStyle(RecordTimeColor.metadata)
                        Spacer()
                        Button("完成") { preview = nil }.keyboardShortcut(.cancelAction)
                    }
                    DiaryPhotoImage(item: item, expanded: true)
                }.padding()
                #if os(macOS)
                .frame(width: 620, height: 500)
                #endif
            }
        }
    }
}

struct DiaryPhotoImage: View {
    let item: DiaryPhoto
    let expanded: Bool
    var timestamp = true
    var cover = false
    private struct Request: Equatable { let id: String; let expanded: Bool }
    @State private var request: PHImageRequestID?
    @State private var generation = UUID()
    @State private var imageID: String?
    @State private var image: Image?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            if let illustration = item.illustration {
                let theme: (String, Color) = {
                    if illustration.contains("咖啡") { return ("cup.and.saucer", .brown) }
                    if illustration.contains("白板") { return ("chart.bar", .teal) }
                    if illustration.contains("餐") { return ("fork.knife", .orange) }
                    if illustration.contains("手表") { return ("applewatch", .indigo) }
                    return ("square.stack", .blue)
                }()
                LinearGradient(colors: [theme.1, theme.1.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Color.black.opacity(0.17)
                VStack(spacing: 6) {
                    NevenActionIcon.named(theme.0, size: expanded ? 36 : 24).font(expanded ? .largeTitle : .title2)
                    Text(illustration).font(expanded ? .headline : .caption.bold())
                    Text(item.time + " · 示意图").font(.caption2)
                }.foregroundStyle(.white)
            } else if let image, imageID == item.id {
                image.resizable().aspectRatio(contentMode: item.screenshot || (expanded && !cover) ? .fit : .fill)
            } else if unavailable {
                NevenActionIcon.cloudOffline.image()
            } else { ProgressView() }
        }
        .overlay(alignment: .bottomLeading) {
            if timestamp && !expanded && item.illustration == nil {
                Text(item.time).font(.caption2.monospacedDigit()).foregroundStyle(.white).padding(4)
                    .background(.black.opacity(0.48), in: Capsule()).padding(6)
            }
        }
        .clipped()
        .privacySensitive()
        .task(id: Request(id: item.id, expanded: expanded)) {
            cancel()
            let token = generation
            if imageID != item.id { image = nil; imageID = item.id }
            unavailable = false
            guard item.illustration == nil else { return }
            // Coalesce fast sweeps. Avoid repeatedly opening PhotoKit assets
            // for frames that never settle under the playhead.
            if !timestamp {
                do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            }
            guard !Task.isCancelled, generation == token else { return }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject else {
                unavailable = true
                return
            }
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = expanded
            options.resizeMode = .fast
            let size: CGFloat = expanded ? 1800 : (cover ? 1152 : 660)
            request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: size, height: size),
                                                             contentMode: expanded && !cover ? .aspectFit : .aspectFill,
                                                             options: options) { result, info in
                guard info?[PHImageCancelledKey] as? Bool != true else { return }
                DispatchQueue.main.async {
                    guard generation == token else { return }
                    if let result {
                        #if os(iOS)
                        image = Image(uiImage: result)
                        #else
                        image = Image(nsImage: result)
                        #endif
                    } else { unavailable = true }
                }
            }
        }
        .onDisappear(perform: cancel)
    }

    private func cancel() {
        generation = UUID()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
    }
}
