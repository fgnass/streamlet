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

    private var webView: WKWebView?

    /// `script` is the body of an async function. It returns null to be asked again.
    func run(_ url: URL, script: String, arguments: [String: Any] = [:], timeout: TimeInterval = 30) async throws -> Any {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        webView.customUserAgent = ServiceWebView.Coordinator.userAgent
        webView.navigationDelegate = self
        self.webView = webView
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            self.webView = nil
        }
        webView.load(URLRequest(url: url))

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 700_000_000)
            // Only on the site itself, not on the page of a bot check on another host.
            guard let host = webView.url?.host, let siteHost = url.host,
                  host == siteHost || host.hasSuffix("." + siteHost) || siteHost.hasSuffix("." + host),
                  !webView.isLoading,
                  let value = try? await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient),
                  !(value is NSNull)
            else { continue }
            return value
        }
        throw NoAnswer(site: url.host ?? "The site")
    }

    /// Only web pages: a page cannot send the hidden view to another app or a file.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        return scheme == "https" || scheme == "http" || scheme == "about" ? .allow : .cancel
    }
}
