import AppKit
import WebKit

/// A page in a web view that nobody sees, with the cookies of the service pages. A script
/// asks the site from there, as the site itself does. The script runs again and again
/// until it gives a result: a bot check or a slow page can take some seconds.
@MainActor
final class HiddenPage: NSObject, WKNavigationDelegate {
    struct NoAnswer: LocalizedError {
        var site: String
        var errorDescription: String? { "\(site) did not answer." }
    }

    /// The page while it is open
    private(set) var webView: WKWebView?
    private var world: WKContentWorld = .defaultClient
    private var site: URL?

    /// `script` is the body of an async function. It returns null to be asked again.
    /// `startScript` runs in the page before the page's own scripts. With it, `script`
    /// runs in the world of the page too, so it can use what `startScript` set up.
    func run(_ url: URL, script: String, arguments: [String: Any] = [:], startScript: String? = nil,
             timeout: TimeInterval = 30) async throws -> Any {
        defer { close() }
        return try await open(url, until: script, arguments: arguments, startScript: startScript, timeout: timeout)
    }

    /// Opens the page and keeps it open until `close()`. Returns the first value of
    /// `script` that is not null, like `run`.
    @discardableResult
    func open(_ url: URL, until script: String, arguments: [String: Any] = [:], startScript: String? = nil,
              timeout: TimeInterval = 30) async throws -> Any {
        close()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        if let startScript {
            configuration.userContentController.addUserScript(
                WKUserScript(source: startScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        world = startScript == nil ? .defaultClient : .page
        site = url
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        webView.customUserAgent = ServiceWebView.Coordinator.userAgent
        webView.navigationDelegate = self
        self.webView = webView
        webView.load(URLRequest(url: url))

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 700_000_000)
            guard isOnSite, !webView.isLoading,
                  let value = try? await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: world),
                  !(value is NSNull)
            else { continue }
            return value
        }
        close()
        throw NoAnswer(site: url.host ?? "The site")
    }

    /// Only on the site itself, not on the page of a bot check on another host
    private var isOnSite: Bool {
        guard let host = webView?.url?.host, let siteHost = site?.host else { return false }
        return host == siteHost || host.hasSuffix("." + siteHost) || siteHost.hasSuffix("." + host)
    }

    func close() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
    }

    /// Only web pages: a page cannot send the hidden view to another app or a file.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        return scheme == "https" || scheme == "http" || scheme == "about" ? .allow : .cancel
    }
}
