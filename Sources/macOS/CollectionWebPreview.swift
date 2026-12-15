import AppKit
import SwiftUI
import WebKit

@MainActor
final class CollectionWebReader: ObservableObject {
    final class Container: NSView {
        let url: URL
        let content: NSView

        init(url: URL, content: NSView) {
            self.url = url
            self.content = content
            super.init(frame: .zero)
            restoreContent()
        }

        required init?(coder: NSCoder) { nil }

        func restoreContent() {
            content.removeFromSuperview()
            content.translatesAutoresizingMaskIntoConstraints = true
            content.frame = bounds
            content.autoresizingMask = [.width, .height]
            addSubview(content)
        }
    }

    private weak var inline: Container?
    private weak var expanded: Container?

    func attach(_ container: Container) { inline = container }

    func detach(_ container: Container) {
        if inline === container { inline = nil }
        if expanded === container { OutsideDismissPreview.shared.dismiss() }
    }

    func expand(title: String) {
        guard let source = inline, let parent = source.window, expanded !== source else { return }
        OutsideDismissPreview.shared.show(webpage: source.url, title: title, parent: parent, content: source.content) {
            [weak self, weak source] in
            guard let self else { return }
            self.expanded = nil
            if let source, self.inline === source { source.restoreContent() }
        }
        expanded = source
    }
}

struct CollectionWebPreview: NSViewRepresentable {
    let url: URL
    let reader: CollectionWebReader
    let titleLoaded: (String) -> Void

    func makeCoordinator() -> CollectionWebReader { reader }

    func makeNSView(context: Context) -> CollectionWebReader.Container {
        let content = NSHostingView(rootView: CollectionWebContent(url: url, titleLoaded: titleLoaded))
        content.sizingOptions = []
        let container = CollectionWebReader.Container(url: url, content: content)
        context.coordinator.attach(container)
        return container
    }

    func updateNSView(_ view: CollectionWebReader.Container, context: Context) {}

    static func dismantleNSView(_ view: CollectionWebReader.Container, coordinator: CollectionWebReader) {
        coordinator.detach(view)
    }
}

private struct CollectionWebContent: View {
    let url: URL
    let titleLoaded: (String) -> Void
    @State private var phase = Phase.loading
    @State private var attempt = 0

    fileprivate enum Phase { case loading, ready, unavailable }

    var body: some View {
        ZStack {
            if phase == .unavailable {
                ScrollView {
                    VStack(spacing: 10) {
                        Text("网页暂时无法预览")
                            .font(.system(size: 13))
                            .foregroundStyle(SuishouTheme.muted)
                        Button("重试") {
                            attempt += 1
                            phase = .loading
                        }
                        .controlSize(.small)
                        CollectionLinkCardSummary(url: url, savedTitle: nil, showsPlaceholder: false)
                    }
                    .padding(16)
                }
            } else {
                CollectionWebView(url: url, phaseChanged: { phase = $0 }, titleLoaded: titleLoaded)
                    .id(attempt)
                    .opacity(phase == .ready ? 1 : 0)
                    .accessibilityHidden(phase != .ready)
                if phase == .loading {
                    ProgressView().controlSize(.small).accessibilityLabel("正在加载网页")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SuishouTheme.field)
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(SuishouTheme.line).allowsHitTesting(false)
        }
        .accessibilityIdentifier("collectionWebPreview")
        .task(id: attempt) {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            if phase == .loading { phase = .unavailable }
        }
    }
}

private struct CollectionWebView: NSViewRepresentable {
    let url: URL
    let phaseChanged: (CollectionWebContent.Phase) -> Void
    let titleLoaded: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(phaseChanged: phaseChanged, titleLoaded: titleLoaded)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.addUserScript(WKUserScript(source: collectionReadingPositionScript,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let view = ReadingWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url, timeoutInterval: 20))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    private final class ReadingWebView: WKWebView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusWhenExpanded()
        }

        func focusWhenExpanded() {
            if let panel = window as? NSPanel, panel.isKeyWindow {
                panel.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let phaseChanged: (CollectionWebContent.Phase) -> Void
        let titleLoaded: (String) -> Void
        private var activeNavigation: WKNavigation?

        init(phaseChanged: @escaping (CollectionWebContent.Phase) -> Void, titleLoaded: @escaping (String) -> Void) {
            self.phaseChanged = phaseChanged
            self.titleLoaded = titleLoaded
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, isPreviewURL(url), !action.shouldPerformDownload,
                  action.request.httpMethod == "GET" else {
                if action.targetFrame?.isMainFrame == true, action.navigationType == .other {
                    phaseChanged(.unavailable)
                }
                return .cancel
            }
            if action.navigationType == .linkActivated && action.targetFrame?.isMainFrame != false {
                NSWorkspace.shared.open(url)
                return .cancel
            }
            return action.targetFrame == nil ? .cancel : .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard response.isForMainFrame else { return .allow }
            guard response.canShowMIMEType, let http = response.response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), http.statusCode != 204, http.statusCode != 205,
                  let url = http.url, isPreviewURL(url) else {
                phaseChanged(.unavailable)
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            activeNavigation = navigation
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            phaseChanged(.ready)
            (webView as? ReadingWebView)?.focusWhenExpanded()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard activeNavigation === navigation, let loadedURL = webView.url else { return }
            activeNavigation = nil
            let script = """
                return [document.querySelector('meta[property="og:title"]')?.content,
                        document.querySelector('#activity-name, article h1')?.textContent,
                        document.title].map(value => value || '');
                """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak webView] result in
                guard let self, webView?.url == loadedURL, self.activeNavigation == nil,
                      case let .success(candidates as [String]) = result,
                      let title = candidates.lazy.compactMap({ SharePreview.readableTitle($0, for: loadedURL) }).first else { return }
                self.titleLoaded(title)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(error, in: navigation)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleFailure(error, in: navigation)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            phaseChanged(.unavailable)
        }

        private func handleFailure(_ error: Error, in navigation: WKNavigation?) {
            guard let navigation, activeNavigation === navigation else { return }
            activeNavigation = nil
            let error = error as NSError
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            phaseChanged(.unavailable)
        }
    }
}
