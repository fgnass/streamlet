import AppKit
import StreamletFeeds
import WebKit

/// Loads a page in a web view that nobody sees and reads its tracks.
/// A real browser engine gets past bot checks (byte.fm uses Cloudflare) and has the
/// cookies of the services. Nothing on the page can play: media needs a user action.
@MainActor
final class PageLoader: NSObject, WKNavigationDelegate {
    enum LoadError: LocalizedError {
        case unsupported
        case failed(String)
        case noTracks

        var errorDescription: String? {
            switch self {
            case .unsupported:
                return "Streamlet cannot read tracks from this page yet. It knows byte.fm blogs and shows, YouTube videos and Spotify playlists."
            case .failed(let reason):
                return "The page did not load: \(reason)"
            case .noTracks:
                return "The page has no tracks that Streamlet can read."
            }
        }
    }

    struct Result {
        var pageURL: URL
        var pageTitle: String?
        var candidates: [Candidate]
    }

    /// The page gets this long to show its data.
    private static let timeout: TimeInterval = 25
    private static let pollInterval: UInt64 = 500_000_000

    private var webView: WKWebView?
    private var navigationError: Error?

    func load(_ url: URL) async throws -> Result {
        guard let route = PageRoute.route(for: url) else { throw LoadError.unsupported }
        let webView = makeWebView()
        self.webView = webView
        navigationError = nil
        defer { close() }
        webView.load(URLRequest(url: route.loadURL))

        // Pages build their content with scripts, some time after the load event.
        // Ask again until the data is there.
        let deadline = Date().addingTimeInterval(Self.timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: Self.pollInterval)
            if let error = navigationError { throw LoadError.failed(error.localizedDescription) }
            guard let data = await extract(route.extractor, in: webView) else { continue }
            let candidates = PageInterpreter.candidates(from: data, pageURL: url)
            guard !candidates.isEmpty else { continue }
            let title = try? await webView.evaluateJavaScript("document.title") as? String
            return Result(pageURL: url, pageTitle: PlayerState.validText(title), candidates: candidates)
        }
        throw LoadError.noTracks
    }

    func cancel() { close() }

    private func close() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeAllUserScripts()
        webView = nil
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The same data store as the service pages: cookies and consent choices apply here too.
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.addUserScript(
            WKUserScript(source: PageExtractorScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        webView.customUserAgent = ServiceWebView.Coordinator.userAgent
        webView.navigationDelegate = self
        return webView
    }

    /// The raw data of the page, or nil while the page does not have it yet.
    private func extract(_ extractor: PageExtractor, in webView: WKWebView) async -> PageData? {
        // The script can be missing for a moment while a new document starts.
        let value = try? await webView.callAsyncJavaScript(
            "return window.__streamletExtract ? window.__streamletExtract(name) : null;",
            arguments: ["name": extractor.rawValue], in: nil, contentWorld: .page)
        guard let value, !(value is NSNull), JSONSerialization.isValidJSONObject(value),
              let json = try? JSONSerialization.data(withJSONObject: value)
        else { return nil }
        return PageData.decode(json)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    /// A redirect or a script navigation cancels the first load. That is no failure.
    private func noteFailure(_ error: Error) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        navigationError = error
    }

    /// Only web pages: a page cannot send the hidden view to another app or a file.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        return scheme == "https" || scheme == "http" || scheme == "about" ? .allow : .cancel
    }
}

#if DEBUG
extension PageLoader {
    /// `--read-tracks <url>`: reads the tracks of a page, prints them and quits.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--read-tracks"), index + 1 < args.count,
              let url = URL(string: args[index + 1]) else { return }
        let loader = PageLoader()
        Task { @MainActor in
            let start = Date()
            do {
                let result = try await loader.load(url)
                print("Title: \(result.pageTitle ?? "-")")
                for candidate in result.candidates {
                    let offset = candidate.offset.map { PlayerState.formatTime($0) + " " } ?? ""
                    print("  \(offset)\(candidate.item.displayName)")
                }
                print("\(result.candidates.count) items in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
            } catch {
                print("Error: \(error.localizedDescription)")
            }
            exit(0)
        }
    }
}
#endif
