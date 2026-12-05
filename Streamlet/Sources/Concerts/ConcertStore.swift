import Foundation
import StreamletFeeds
import WebKit

/// The concerts of the concert calendars and the city of the user. The player asks it
/// whether the artist of the current track plays soon in this city.
/// The calendars are read when Streamlet starts or the concerts window opens and the
/// last reading is old. Concerts are saved in Application Support.
@MainActor
final class ConcertStore: ObservableObject {
    static let shared = ConcertStore()

    @Published private(set) var concerts: [Concert] = [] { didSet { rebuildIndex() } }
    @Published private(set) var loadedAt: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    /// The city of the user, nil until the user selects one
    @Published var city: String? {
        didSet {
            UserDefaults.standard.set(city, forKey: Self.cityKey)
            rebuildIndex()
        }
    }
    @Published private(set) var index = ConcertIndex(concerts: [], city: nil) { didSet { updatePlaying() } }
    /// The artist of the track that plays now
    private(set) var playingArtist: String?
    /// The coming concerts in the city of the artist that plays now, in date order
    @Published private(set) var playingConcerts: [Concert] = []

    /// A reading counts this long.
    static let maxAge: TimeInterval = 12 * 60 * 60
    private static let cityKey = "concertCity"

    private let file: URL
    private var task: Task<Void, Never>?

    private struct Saved: Codable {
        var concerts: [Concert]
        var loadedAt: Date
    }

    init(directory: URL? = nil) {
        let directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        file = directory.appendingPathComponent("concerts.json")
        city = UserDefaults.standard.string(forKey: Self.cityKey)
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            concerts = saved.concerts
            loadedAt = saved.loadedAt
        }
        rebuildIndex()
    }

    private func rebuildIndex() {
        index = ConcertIndex(concerts: concerts, city: city)
    }

    static var today: String { Concert.dayString(Date()) }

    /// The next concert in the city of the artist that plays now
    var nextPlayingConcert: Concert? { playingConcerts.first }

    func setPlayingArtist(_ artist: String?) {
        guard artist != playingArtist else { return }
        playingArtist = artist
        updatePlaying()
    }

    private func updatePlaying() {
        let concerts = playingArtist.map { index.concerts(forArtist: $0, today: Self.today) } ?? []
        if concerts != playingConcerts { playingConcerts = concerts }
    }

    /// The cities with the most concerts first
    var cities: [(name: String, count: Int)] {
        let today = Self.today
        var counts: [String: Int] = [:]
        for concert in concerts where concert.isUpcoming(from: today) && !concert.city.isEmpty {
            counts[concert.city, default: 0] += 1
        }
        return counts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// The coming concerts in the city of the user, in date order
    var upcomingInCity: [Concert] {
        guard let city else { return [] }
        let today = Self.today
        return concerts
            .filter { $0.city.caseInsensitiveCompare(city) == .orderedSame && $0.isUpcoming(from: today) }
            .sorted { $0.day != $1.day ? $0.day < $1.day : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Reading

    func refreshIfStale(now: Date = Date()) {
        if loadedAt.map({ now.timeIntervalSince($0) > Self.maxAge }) ?? true { refresh() }
    }

    func refresh() {
        guard task == nil else { return }
        isLoading = true
        task = Task { [weak self] in
            do {
                let data = try await ByteFMReader().read()
                let concerts = try ByteFMConcerts.parse(data)
                guard let self else { return }
                self.concerts = concerts
                self.loadedAt = Date()
                self.error = nil
                self.save()
            } catch {
                self?.error = error.localizedDescription
            }
            self?.isLoading = false
            self?.task = nil
        }
    }

    private func save() {
        guard let loadedAt else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(concerts: concerts, loadedAt: loadedAt)).write(to: file, options: .atomic)
        } catch {
            print("Streamlet: cannot save concerts: \(error.localizedDescription)")
        }
    }
}

/// Reads the concert calendar of Byte FM in a web view that nobody sees. The site has a
/// bot check: the page passes it, then the page asks its own API for the concerts.
@MainActor
final class ByteFMReader: NSObject, WKNavigationDelegate {
    enum ReadError: LocalizedError {
        case timeout
        var errorDescription: String? { "Byte FM did not send its concerts." }
    }

    private static let timeout: TimeInterval = 30
    private var webView: WKWebView?

    func read() async throws -> Data {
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
        webView.load(URLRequest(url: ByteFMConcerts.pageURL))

        let deadline = Date().addingTimeInterval(Self.timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            // Only on the page of Byte FM itself, not on the page of the bot check.
            guard webView.url?.host?.hasSuffix("byte.fm") == true,
                  let value = try? await webView.callAsyncJavaScript(
                    """
                    if (document.title.startsWith('Just a moment')) return null;
                    const response = await fetch(path, { headers: { 'Accept': 'application/json' } });
                    if (!response.ok) return null;
                    return await response.text();
                    """,
                    arguments: ["path": ByteFMConcerts.apiPath], in: nil, contentWorld: .defaultClient),
                  let text = value as? String, text.hasPrefix("[")
            else { continue }
            return Data(text.utf8)
        }
        throw ReadError.timeout
    }

    /// Only web pages: a page cannot send the hidden view to another app or a file.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        return scheme == "https" || scheme == "http" || scheme == "about" ? .allow : .cancel
    }
}

#if DEBUG
extension ByteFMReader {
    /// `--read-concerts [city]`: reads the concert calendar of Byte FM, prints the concerts
    /// of the city and quits.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--read-concerts") else { return }
        let city = index + 1 < args.count ? args[index + 1] : nil
        Task { @MainActor in
            let start = Date()
            do {
                let concerts = try ByteFMConcerts.parse(try await ByteFMReader().read())
                print("\(concerts.count) concerts in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
                for concert in concerts where city.map({ concert.city.caseInsensitiveCompare($0) == .orderedSame }) ?? false {
                    print("  \(concert.day)  \(concert.name) · \(concert.venue)\(concert.isCanceled ? " (canceled)" : "")")
                }
            } catch {
                print("Error: \(error.localizedDescription)")
            }
            exit(0)
        }
    }
}
#endif
