import SwiftUI
import Photos
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct DiaryPhoto: Identifiable, Sendable {
    let id: String
    let minute: Int
    var illustration: String? = nil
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
            items.append(.init(id: asset.localIdentifier, minute: DiaryActivity.minute(time)))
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
    @State private var explaining = false

    private var allowed: Bool { status == .authorized || status == .limited }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content(enabled && allowed && loaded?.day == day ? (loaded?.photos ?? []) : [])
            #if os(macOS)
            if !day.isEmpty {
                Divider()
                HStack {
                    Label("当天照片", systemImage: "photo.on.rectangle.angled").font(.callout.weight(.medium))
                    Spacer()
                    Button(enabled ? "停止关联" : "关联相册") {
                        if enabled { enabled = false; loaded = nil }
                        else { explaining = true }
                    }.buttonStyle(.borderless).frame(minHeight: 38)
                }
                if status == .denied || status == .restricted {
                    Text("未获得照片访问权限。可在系统设置的隐私与安全性中允许访问照片。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if enabled && allowed {
                    Text((status == .limited ? "仅可见已选照片。 " : "") +
                         (loaded?.day == day && loaded?.photos.isEmpty == true ? "当天没有可显示的照片。" : "按拍摄时间关联，仅在此设备显示。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            #endif
        }
        #if os(macOS)
        .confirmationDialog("关联日记与照片", isPresented: $explaining, titleVisibility: .visible) {
            Button("继续") {
                Task {
                    status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    enabled = allowed
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("打开日记时，按拍摄时间展示当天可访问的照片和截图。停留时段仅作参考，照片不会写入日记或发给 AI。可随时停止关联。")
        }
        #endif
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
        .onDisappear { changes.observe(false) }
    }
}

struct DiaryPhotoStrip: View {
    let photos: [DiaryPhoto]
    @State private var preview: DiaryPhoto?
    var body: some View {
        if !photos.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(photos) { item in
                        Button { preview = item } label: {
                            DiaryPhotoImage(item: item, expanded: false)
                                .frame(width: 136, height: 100)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(item.time + " 的照片")
                    }
                }
            }.frame(height: 100).scrollIndicators(.hidden)
            .sheet(item: $preview) { item in
                VStack {
                    HStack {
                        Text(item.time).monospacedDigit()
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

private struct DiaryPhotoImage: View {
    let item: DiaryPhoto
    let expanded: Bool
    @State private var request: PHImageRequestID?
    @State private var image: Image?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            if let illustration = item.illustration {
                let theme: (String, Color) = {
                    if illustration.contains("咖啡") { return ("cup.and.saucer.fill", .brown) }
                    if illustration.contains("白板") { return ("chart.xyaxis.line", .teal) }
                    if illustration.contains("餐") { return ("fork.knife", .orange) }
                    if illustration.contains("手表") { return ("applewatch", .indigo) }
                    return ("rectangle.on.rectangle", .blue)
                }()
                LinearGradient(colors: [theme.1, theme.1.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Color.black.opacity(0.17)
                VStack(spacing: 6) {
                    Image(systemName: theme.0).font(expanded ? .largeTitle : .title2)
                    Text(illustration).font(expanded ? .headline : .caption.bold())
                    Text(item.time + " · 示意图").font(.caption2)
                }.foregroundStyle(.white)
            } else if let image {
                image.resizable().aspectRatio(contentMode: expanded ? .fit : .fill)
            } else if unavailable {
                Image(systemName: "icloud.slash")
            } else { ProgressView() }
        }
        .overlay(alignment: .bottomLeading) {
            if !expanded && item.illustration == nil {
                Text(item.time).font(.caption2.monospacedDigit()).foregroundStyle(.white).padding(4)
                    .background(.black.opacity(0.48), in: Capsule()).padding(6)
            }
        }
        .onAppear {
            guard item.illustration == nil else { return }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject else {
                unavailable = true
                return
            }
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = expanded
            options.resizeMode = .fast
            let size: CGFloat = expanded ? 1800 : 408
            request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: size, height: size),
                                                             contentMode: expanded ? .aspectFit : .aspectFill,
                                                             options: options) { result, info in
                guard info?[PHImageCancelledKey] as? Bool != true else { return }
                DispatchQueue.main.async {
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
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            request = nil
        }
    }
}
