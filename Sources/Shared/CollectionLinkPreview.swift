import SwiftUI
import UniformTypeIdentifiers
import ImageIO

/// Each app's own defaults hold this consent, never synced across apps or devices.
enum LinkPreviewPolicy {
    static let key = "bracket.public.allowLinkPreviews"
    static var automatic: Bool { UserDefaults.standard.bool(forKey: key) }
}

func isPreviewURL(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
    return true
}

enum CollectionLinkPlatform: Sendable {
    case wechat, x, xiaohongshu, douyin

    init?(_ url: URL) {
        guard let host = url.host?.lowercased() else { return nil }
        switch host {
        case "mp.weixin.qq.com": self = .wechat
        case "x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com": self = .x
        case "xiaohongshu.com", "www.xiaohongshu.com", "m.xiaohongshu.com", "xhslink.com", "www.xhslink.com",
             "xhslink.cn", "www.xhslink.cn": self = .xiaohongshu
        case "douyin.com", "www.douyin.com", "v.douyin.com", "m.douyin.com", "iesdouyin.com", "www.iesdouyin.com": self = .douyin
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .wechat: "微信公众号"
        case .x: "X"
        case .xiaohongshu: "小红书"
        case .douyin: "抖音"
        }
    }

    var symbol: String {
        switch self {
        case .wechat: "bubble.left.and.bubble.right.fill"
        case .x: "xmark"
        case .xiaohongshu: "book.closed.fill"
        case .douyin: "music.note"
        }
    }

    fileprivate func allowsPage(_ url: URL) -> Bool {
        guard CollectionLinkPlatform(url) == self, SharePreview.allowsHTTPS(url) else { return false }
        let path = url.path
        switch self {
        case .wechat:
            return path.range(of: #"^/s(?:/[A-Za-z0-9_-]+)?/?$"#, options: .regularExpression) != nil
        case .x:
            return path.range(of: #"^/(?:[A-Za-z0-9_]+/status|i/(?:web/)?status|i/article)/[0-9]+(?:/(?:photo|video)/[0-9]+)?/?$"#,
                              options: .regularExpression) != nil
        case .xiaohongshu, .douyin:
            if let host = url.host?.lowercased(), host.contains("xhslink.") || host == "v.douyin.com" {
                return path.range(of: #"^/(?:[aom]/)?[A-Za-z0-9_-]+/?$"#, options: .regularExpression) != nil
            }
            let pattern = self == .xiaohongshu
                ? #"^/(?:explore|discovery/item|user/profile/[A-Za-z0-9]+)/[A-Za-z0-9]+/?$"#
                : #"^/(?:share/)?(?:video|note)/[0-9]+/?$"#
            return path.range(of: pattern, options: .regularExpression) != nil
        }
    }

    fileprivate func allowsCover(_ url: URL) -> Bool {
        guard SharePreview.allowsHTTPS(url), let host = url.host?.lowercased() else { return false }
        let domains: [String]
        switch self {
        case .wechat: domains = ["qpic.cn", "qlogo.cn"]
        case .x: domains = ["twimg.com"]
        case .xiaohongshu: domains = ["xhscdn.com", "xhsimg.com", "xiaohongshu.com"]
        case .douyin: domains = ["douyinpic.com", "douyincdn.com", "byteimg.com", "douyinstatic.com", "amemv.com"]
        }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

struct SharePreview: Codable, Sendable {
    let url: URL
    let title: String?
    let source: String?
    let summary: String?
    let cover: Data?
    var searchableFields: [String] { [title, summary, source].compactMap { $0 } }
    #if os(macOS)
    var coverImage: NSImage? { cover.flatMap { NSImage(data: $0) } }
    #endif

    static func readableTitle(_ value: String?, for url: URL) -> String? {
        guard let title = clean(value, max: 180),
              title.caseInsensitiveCompare(url.host ?? "") != .orderedSame,
              title != CollectionLinkPlatform(url)?.name, title != "微信公众平台", title != "Twitter",
              title.range(of: unavailableTitle, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return title
    }

    private static let unavailableTitle = #"^(?:安全验证|访问受限|请在微信客户端打开|网页无法打开|内容无法查看|Verify |Just a moment)"#

    static func allowsHTTPS(_ url: URL) -> Bool {
        isPreviewURL(url) && url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443)
    }

    private static func allowsPublicPage(_ url: URL) -> Bool {
        guard isPreviewURL(url), let host = url.host?.lowercased(),
              url.port == nil || url.port == (url.scheme?.lowercased() == "https" ? 443 : 80),
              let tld = host.split(separator: ".").last, host.contains("."),
              tld.contains(where: { $0.isLetter }),
              !["local", "localhost", "internal", "lan", "home", "test", "invalid"].contains(tld)
        else { return false }
        return true
    }

    static func fetch(_ url: URL, configuration: URLSessionConfiguration = .ephemeral, draft: Bool = false) async -> SharePreview? {
        guard LinkPreviewPolicy.automatic else { return nil }
        let platform = CollectionLinkPlatform(url)
        guard var destination = URLComponents(url: url, resolvingAgainstBaseURL: false),
              url.port == nil || url.port == 80 || url.port == 443 else { return nil }
        if platform != nil {
            destination.scheme = "https"
            destination.port = nil
        }
        destination.fragment = nil
        guard let page = destination.url else { return nil }
        let allowPage: @Sendable (URL) -> Bool = { candidate in
            if let platform { return platform.allowsPage(candidate) }
            guard allowsPublicPage(candidate) else { return false }
            func host(_ address: URL) -> String? {
                address.host?.lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
            }
            return host(candidate) == host(page)
        }
        guard allowPage(page) else { return nil }
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let pageResponse = await request(page, through: session, allow: allowPage,
                                         accepts: ["text/html", "application/xhtml+xml"], limit: 384_000)
        let html = pageResponse.map { String(decoding: $0.0, as: UTF8.self) } ?? ""
        let meta = attributes(in: html)
        let htmlTitle = firstCapture(#"<title\b[^>]*>([\s\S]*?)</title>"#, in: html).flatMap { clean($0, max: 180) }
        guard ![htmlTitle, meta["og:title"]].contains(where: { value in
            value?.range(of: unavailableTitle, options: [.regularExpression, .caseInsensitive]) != nil
        }) else { return nil }
        func publicValue(_ value: String) -> String? {
            guard platform == .wechat else { return nil }
            return firstCapture(#"\b"# + value + #"\s*=\s*["']([^"'\r\n]*)"#, in: html)
        }
        var title = [meta["og:title"], meta["twitter:title"], publicValue("msg_title"), htmlTitle]
            .lazy.compactMap { readableTitle($0, for: url) }.first
        var summary = clean(meta["og:description"] ?? meta["twitter:description"] ?? publicValue("msg_desc") ?? meta["description"],
                            max: 420)
        var source = clean(publicValue("nickname") ?? meta["og:site_name"], max: 80)
        if !draft, platform == .x, summary == nil, !Task.isCancelled, let post = await xPost(page, through: session) {
            title = title ?? post.title
            source = source ?? post.source
            summary = post.summary
        }
        var cover: Data?
        if let raw = meta["og:image:secure_url"] ?? meta["og:image"] ?? meta["twitter:image"] ?? publicValue("msg_cdn_url"),
           let image = URL(string: decode(raw), relativeTo: pageResponse?.1 ?? page)?.absoluteURL, !Task.isCancelled {
            let imageResponse = await request(image, through: session, allow: { candidate in
                platform?.allowsCover(candidate) ?? (allowsPublicPage(candidate) && allowsHTTPS(candidate))
            },
                                              accepts: ["image/png", "image/jpeg", "image/webp", "image/gif"], limit: 4_000_000)
            cover = imageResponse.flatMap { coverThumbnail($0.0) }
        }
        guard title != nil || summary != nil || cover != nil else { return nil }
        return SharePreview(url: url, title: title, source: source, summary: summary == title ? nil : summary, cover: cover)
    }

    private static func xPost(_ post: URL, through session: URLSession) async -> (title: String?, source: String?, summary: String)? {
        guard post.path.contains("/status/"), var endpoint = URLComponents(string: "https://publish.twitter.com/oembed") else { return nil }
        endpoint.queryItems = [
            URLQueryItem(name: "url", value: post.absoluteString), URLQueryItem(name: "omit_script", value: "1"),
            URLQueryItem(name: "hide_thread", value: "1"), URLQueryItem(name: "dnt", value: "1")
        ]
        guard let url = endpoint.url,
              let (data, _) = await request(url, through: session, allow: { candidate in
                  allowsHTTPS(candidate) && ["publish.twitter.com", "publish.x.com"].contains(candidate.host) && candidate.path == "/oembed"
              }, accepts: ["application/json"], limit: 64_000),
              let payload = try? JSONDecoder().decode(XShareResponse.self, from: data),
              let paragraph = firstCapture(#"<p\b[^>]*>([\s\S]*?)</p>"#, in: payload.html),
              let summary = clean(paragraph.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression), max: 420) else { return nil }
        let source = clean(payload.authorName, max: 80)
        return (source.map { $0 + " 的帖子" }, source, summary)
    }

    private struct XShareResponse: Decodable {
        let html: String
        let authorName: String?

        enum CodingKeys: String, CodingKey {
            case html
            case authorName = "author_name"
        }
    }

    private static func request(_ url: URL, through session: URLSession, allow: @escaping @Sendable (URL) -> Bool,
                                accepts: [String], limit: Int) async -> (Data, URL)? {
        guard LinkPreviewPolicy.automatic else { return nil }
        guard allow(url), !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.setValue(accepts.joined(separator: ", "), forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: ShareRedirect(allow: allow))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let mime = http.mimeType?.lowercased(), accepts.contains(mime),
                  let finalURL = http.url, allow(finalURL) else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                if data.count == limit {
                    bytes.task.cancel()
                    if mime.hasPrefix("image/") { return nil }
                    break
                }
                data.append(byte)
            }
            return (data, finalURL)
        } catch {
            return nil
        }
    }

    private static func attributes(in html: String) -> [String: String] {
        let tags = matches(#"<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>"#, in: html)
        var result: [String: String] = [:]
        for tag in tags {
            let text = String(tag[0])
            let pairs = matches(#"([A-Za-z][\w:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#, in: text)
            var attributes: [String: String] = [:]
            for pair in pairs {
                attributes[pair[1].lowercased()] = pair.dropFirst(2).first(where: { !$0.isEmpty }).map(String.init)
            }
            if let key = (attributes["property"] ?? attributes["name"])?.lowercased(), let value = attributes["content"],
               result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    private static func coverThumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024
        ] as CFDictionary) else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first.flatMap { $0.count > 1 ? String($0[1]) : nil }
    }

    private static func matches(_ pattern: String, in text: String) -> [[Substring]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { text[$0] } ?? ""
            }
        }
    }

    private static func clean(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let value = decode(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return value.isEmpty ? nil : String(value.prefix(max))
    }

    private static func decode(_ text: String) -> String {
        let known = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        let entities = matches(#"&(#(?:x[0-9a-f]+|[0-9]+)|amp|lt|gt|quot|apos|nbsp);"#, in: text)
        var value = text
        for entity in Set(entities.map({ String($0[1]) })) {
            let replacement = known[entity.lowercased()]
            let literal = entity.dropFirst()
            let hex = literal.first?.lowercased() == "x"
            let point = UInt32(hex ? literal.dropFirst() : literal, radix: hex ? 16 : 10)
            if let decoded = replacement ?? point.flatMap(UnicodeScalar.init).map(String.init) {
                value = value.replacingOccurrences(of: "&" + entity + ";", with: decoded)
            }
        }
        return value.replacingOccurrences(of: #"\/"#, with: "/")
    }
}

private final class ShareRedirect: NSObject, URLSessionTaskDelegate {
    private let allow: @Sendable (URL) -> Bool

    init(allow: @escaping @Sendable (URL) -> Bool) { self.allow = allow }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, allow(url) else { return nil }
        return request
    }
}

/// The page can load independently from the editor. Saving never waits for a response.
struct EntryLinkCard: View {
    let url: URL
    @State private var metadata: SharePreview?

    private var thumbnail: Image? {
        #if os(macOS)
        metadata?.coverImage.map { Image(nsImage: $0) }
        #else
        metadata?.cover.flatMap { UIImage(data: $0) }.map { Image(uiImage: $0) }
        #endif
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail { thumbnail.resizable().scaledToFill() }
                else { NevenActionIcon.link.image(18).foregroundStyle(.secondary) }
            }
            .frame(width: 38, height: 38)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: metadata?.title ?? url.host ?? "网页收藏")
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                Text(verbatim: metadata?.summary ?? url.absoluteString)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .task(id: url) {
            metadata = nil
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            let result = await SharePreview.fetch(url, draft: true)
            if !Task.isCancelled { metadata = result }
        }
    }
}
