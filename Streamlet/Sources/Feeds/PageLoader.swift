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
        case noText

        var errorDescription: String? {
            switch self {
            case .unsupported:
                return "Streamlet can only read web pages (http or https)."
            case .failed(let reason):
                return "The page did not load: \(reason)"
            case .noTracks:
                return "The page has no tracks that Streamlet can read."
            case .noText:
                return "The page showed no text in time. Streamlet tries again at the next reading."
            }
        }
    }

    struct Result {
        var pageURL: URL
        var pageTitle: String?
        var candidates: [Candidate]
    }

    /// The page gets this long to show its data.
    nonisolated private static let timeout: TimeInterval = 25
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
        var genericDeadline: Date?
        while Date() < deadline {
            try await Task.sleep(nanoseconds: Self.pollInterval)
            if let error = navigationError { throw LoadError.failed(error.localizedDescription) }
            guard let data = await extract(route.extractor, in: webView) else { continue }
            let candidates: [Candidate]
            if let page = data.generic {
                // Any page: a few more seconds for content that comes late, then it has no tracks.
                let items = GenericReader.items(from: page)
                if items.isEmpty {
                    if genericDeadline == nil { genericDeadline = Date().addingTimeInterval(4) }
                    if let end = genericDeadline, Date() > end { throw LoadError.noTracks }
                    continue
                }
                candidates = await Self.candidates(of: items)
                try Task.checkCancellation()
                guard !candidates.isEmpty else { throw LoadError.noTracks }
            } else {
                candidates = PageInterpreter.candidates(from: data, pageURL: url)
                guard !candidates.isEmpty else { continue }
            }
            let title = try? await webView.evaluateJavaScript("document.title") as? String
            return Result(pageURL: url, pageTitle: PlayerState.validText(title), candidates: candidates)
        }
        throw LoadError.noTracks
    }

    /// The text of a page as the generic extractor reads it, for the language model.
    /// Also for pages that have an extractor of their own.
    func loadText(_ url: URL) async throws -> (text: String, title: String?) {
        try await loadSettled(url) { webView in
            guard let page = await self.extract(.generic, in: webView)?.generic else { return nil }
            return ModelReading.text(of: page)
        }
    }

    /// A listing, for example the programme of a venue: all its text (see `wholeTextScript`)
    /// and its schema.org data (JSON-LD blocks).
    struct Listing {
        var text: String
        var title: String?
        /// The name that the site gives itself (og:site_name), for example the name of a venue
        var siteName: String?
        var structuredData: [String]
    }

    func loadListing(_ url: URL) async throws -> Listing {
        var blocks: [String] = []
        var siteName: String?
        // Small venue sites are often slow, and Streamlet reads them in the background.
        let page = try await loadSettled(url, timeout: 60) { webView in
            let value = try? await webView.evaluateJavaScript(Self.wholeTextScript)
            guard let result = value as? [String: Any], let text = result["text"] as? String else { return nil }
            blocks = result["structuredData"] as? [String] ?? []
            siteName = PlayerState.validText(result["siteName"] as? String)
            return text
        }
        return Listing(text: page.text, title: page.title, siteName: siteName, structuredData: blocks)
    }

    /// Loads a page and reads its text until the text stops growing: content that comes late.
    private func loadSettled(_ url: URL, timeout: TimeInterval = PageLoader.timeout,
                             read: (WKWebView) async -> String?) async throws -> (text: String, title: String?) {
        guard PageRoute.route(for: url) != nil else { throw LoadError.unsupported }
        let webView = makeWebView()
        self.webView = webView
        navigationError = nil
        defer { close() }
        webView.load(URLRequest(url: url))

        let deadline = Date().addingTimeInterval(timeout)
        var best = ""
        var settleDeadline: Date?
        while Date() < deadline {
            try await Task.sleep(nanoseconds: Self.pollInterval)
            if let error = navigationError { throw LoadError.failed(error.localizedDescription) }
            guard let text = await read(webView) else { continue }
            if text.count > best.count {
                best = text
                // Little text is often a frame that loads its content later.
                settleDeadline = Date().addingTimeInterval(text.count < 1000 ? 5 : 1.5)
            } else if let end = settleDeadline, Date() > end {
                break
            } else if settleDeadline == nil {
                settleDeadline = Date().addingTimeInterval(4)
            }
        }
        guard !best.isEmpty else { throw LoadError.noText }
        let title = try? await webView.evaluateJavaScript("document.title") as? String
        return (best, PlayerState.validText(title))
    }

    /// The tracks of a page in page order. The services tell the tracks of their players,
    /// a few at the same time.
    private static func candidates(of items: [GenericItem]) async -> [Candidate] {
        let reader = EmbedReader(fetch: fetch)
        var results = [[Candidate]](repeating: [], count: items.count)
        await withTaskGroup(of: (Int, [Candidate]).self) { group in
            var next = 0
            func start() {
                while next < items.count {
                    let index = next
                    next += 1
                    switch items[index] {
                    case .candidates(let list):
                        results[index] = list
                    case .embed(let embed, _):
                        group.addTask { (index, await reader.candidates(for: embed)) }
                        return
                    }
                }
            }
            for _ in 0..<6 { start() }
            for await (index, list) in group {
                results[index] = list
                start()
            }
        }
        return GenericReader.merge(results.flatMap { $0 })
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpAdditionalHeaders = ["User-Agent": ServiceWebView.Coordinator.userAgent]
        return URLSession(configuration: configuration)
    }()

    /// A public request to a service, without cookies. Answers are small: at most 4 MB.
    private static func fetch(_ url: URL) async throws -> Data {
        guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 4_000_000 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func cancel() { close() }

    /// All the text of the page, one line per block. Without regard to CSS: a page that
    /// shows its entries with an animation hides them in a web view that nobody sees.
    /// An element in a group of at least three like elements (same tag and first class)
    /// starts with a line of its own: `ConcertReading.groupMark` and its depth.
    /// Also the JSON-LD blocks of the page.
    private static let wholeTextScript = """
        (() => {
          if (!document.body) return null;
          const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'IFRAME', 'CANVAS', 'SELECT']);
          const block = /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|BR|BUTTON|DD|DETAILS|DIALOG|DIV|DL|DT|FIELDSET|FIGCAPTION|FIGURE|FOOTER|FORM|H[1-6]|HEADER|HR|LI|MAIN|NAV|OL|P|PRE|SECTION|SUMMARY|TABLE|TBODY|TD|TH|TR|UL)$/;
          const kind = (el) => el.tagName + '.' + (el.classList[0] || '');
          const lines = [];
          let line = '';
          const flush = () => { const t = line.replace(/\\s+/g, ' ').trim(); if (t) lines.push(t); line = ''; };
          const walk = (node, depth) => {
            const counts = new Map();
            for (const child of node.children) counts.set(kind(child), (counts.get(kind(child)) || 0) + 1);
            for (const child of node.childNodes) {
              if (child.nodeType === 3) { line += child.nodeValue; continue; }
              if (child.nodeType !== 1) continue;
              const tag = child.tagName.toUpperCase();
              if (skip.has(tag)) continue;
              const isBlock = block.test(tag);
              const inGroup = counts.get(kind(child)) >= 3;
              if (isBlock || inGroup) flush();
              if (inGroup) lines.push('\\u001E' + depth);
              walk(child, depth + 1);
              if (isBlock || inGroup) flush();
            }
          };
          walk(document.body, 0);
          flush();
          const structuredData = [...document.querySelectorAll('script[type="application/ld+json"]')].map((s) => s.textContent);
          const meta = document.querySelector('meta[property="og:site_name"], meta[name="application-name"]');
          return { text: lines.join('\\n'), structuredData, siteName: meta ? meta.content : null };
        })()
        """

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
    /// With `--ai`, the language model of macOS reads the page.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--read-tracks"), index + 1 < args.count,
              let url = URL(string: args[index + 1]) else { return }
        let loader = PageLoader()
        let useModel = args.contains("--ai")
        Task { @MainActor in
            let start = Date()
            do {
                let result: Result
                if useModel {
                    let page = try await loader.loadText(url)
                    print("Text: \(page.text.count) characters after \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
                    let reading = try await PageModelReader.read(page.text, pageTitle: page.title)
                    if reading.isCut { print("The time ran out.") }
                    result = Result(pageURL: url, pageTitle: page.title, candidates: reading.candidates)
                } else {
                    result = try await loader.load(url)
                }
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
