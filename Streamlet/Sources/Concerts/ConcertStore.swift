import Foundation
import StreamletFeeds
import WebKit

/// The concerts of the concert calendars and the city of the user. The player asks it
/// whether the artist of the current track plays soon in this city. With a Deezer account,
/// it also tells which concerts the user can like: artists of favorite songs, or artists
/// that Deezer finds related to them.
///
/// The data is read when Streamlet starts or the concerts window opens and the last
/// reading is old. All of it is saved in Application Support.
@MainActor
final class ConcertStore: ObservableObject {
    static let shared = ConcertStore()

    @Published private(set) var concerts: [Concert] = [] { didSet { rebuildIndex() } }
    @Published private(set) var loadedAt: Date?
    @Published private(set) var error: String?
    /// The city of the user, nil until the user selects one
    @Published var city: String? {
        didSet {
            guard city != oldValue else { return }
            UserDefaults.standard.set(city, forKey: Self.cityKey)
            rebuildIndex()
            updateMatches()
            if city != nil { refreshIfStale() }
        }
    }
    @Published private(set) var index = ConcertIndex(concerts: [], city: nil) { didSet { updatePlaying() } }
    /// The artist of the track that plays now
    private(set) var playingArtist: String?
    /// The coming concerts in the city of the artist that plays now, in date order
    @Published private(set) var playingConcerts: [Concert] = []

    /// The favorite songs and artists of the user in Deezer
    @Published private(set) var taste: Taste?
    /// Why a concert can be interesting for the user, by concert id
    @Published private(set) var matches: [String: ConcertMatch] = [:]
    /// A picture of an artist of the concert, by concert id
    @Published private(set) var pictures: [String: URL] = [:]
    /// The main genre of the artist of the concert, by concert id
    @Published private(set) var genres: [String: String] = [:]
    /// Events that are no concerts: readings, films, comedy, or no artist that Deezer knows
    @Published private(set) var hidden: Set<String> = []
    /// What went wrong when the tracks of a concert should play
    @Published var playError: String?
    /// What Streamlet does now, for the status line
    @Published private(set) var activity: Activity?

    enum Activity: Equatable {
        case readingConcerts
        case readingTaste
        /// done of total names of artists
        case findingArtists(done: Int, total: Int)
    }

    /// A reading of the concerts counts this long.
    static let maxAge: TimeInterval = 12 * 60 * 60
    /// The favorites of the user count this long.
    static let tasteMaxAge: TimeInterval = 24 * 60 * 60
    /// What Deezer knows about an artist counts this long.
    static let artistMaxAge: TimeInterval = 30 * 24 * 60 * 60
    private static let cityKey = "concertCity"

    private let directory: URL
    private var infos: [String: ArtistInfo] = [:]
    private var task: Task<Void, Never>?

    private struct SavedConcerts: Codable {
        var concerts: [Concert]
        var loadedAt: Date
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        // Without the observer: it would read the concerts before the saved data is there.
        _city = Published(initialValue: UserDefaults.standard.string(forKey: Self.cityKey))
        if let saved: SavedConcerts = load("concerts.json") {
            concerts = saved.concerts
            loadedAt = saved.loadedAt
        }
        taste = load("taste.json")
        infos = load("concert-artists.json") ?? [:]
        rebuildIndex()
        updateMatches()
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

    /// The coming concerts in the city without the events that are no concerts
    var visibleInCity: [Concert] {
        upcomingInCity.filter { !hidden.contains($0.id) }
    }

    /// The concerts that the user can like, the most likely first
    var ranked: [Concert] {
        visibleInCity
            .compactMap { concert in matches[concert.id].map { (concert, $0.score) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.day < $1.0.day }
            .map(\.0)
    }

    private func updateMatches() {
        var pictures: [String: URL] = [:]
        var genres: [String: String] = [:]
        var hidden = Set<String>()
        for concert in upcomingInCity {
            if let url = ConcertMatcher.picture(of: concert, infos: infos) { pictures[concert.id] = url }
            if let genre = ConcertMatcher.genres(of: concert, infos: infos).first { genres[concert.id] = genre }
            if !ConcertMatcher.isMusic(concert, infos: infos) { hidden.insert(concert.id) }
        }
        if pictures != self.pictures { self.pictures = pictures }
        if genres != self.genres { self.genres = genres }
        if hidden != self.hidden { self.hidden = hidden }
        guard let taste else {
            if !matches.isEmpty { matches = [:] }
            return
        }
        let byKey = taste.byKey
        var result: [String: ConcertMatch] = [:]
        for concert in upcomingInCity where !concert.isCanceled && !hidden.contains(concert.id) {
            if let match = ConcertMatcher.match(concert, infos: infos, taste: taste, tasteByKey: byKey) {
                result[concert.id] = match
            }
        }
        if result != matches { matches = result }
    }

    // MARK: Reading

    /// Reads what is old: the concerts, the favorites of the user, the artists of the city.
    func refreshIfStale(now: Date = Date()) {
        let concertsOld = loadedAt.map { now.timeIntervalSince($0) > Self.maxAge } ?? true
        let tasteOld = taste.map { now.timeIntervalSince($0.loadedAt) > Self.tasteMaxAge } ?? true
        run(concerts: concertsOld, taste: tasteOld)
    }

    /// Reads all again. What Deezer knows about the artists stays until it is old.
    func refresh() {
        run(concerts: true, taste: true)
    }

    private func run(concerts readConcerts: Bool, taste readTaste: Bool) {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.work(readConcerts: readConcerts, readTaste: readTaste)
            self?.activity = nil
            self?.task = nil
        }
    }

    private func work(readConcerts: Bool, readTaste: Bool) async {
        error = nil
        if readConcerts || concerts.isEmpty {
            activity = .readingConcerts
            do {
                concerts = try ByteFMConcerts.parse(try await ByteFMReader.read())
                loadedAt = Date()
                save(SavedConcerts(concerts: concerts, loadedAt: loadedAt!), as: "concerts.json")
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        guard city != nil else { return }
        // Without a Deezer account there is nothing to compare, but the pictures of the
        // artists come from Deezer all the same.
        if !(await ServiceLogin.signedIn().contains(.deezer)) {
            taste = nil
        } else if readTaste || taste == nil {
            activity = .readingTaste
            do {
                taste = try await DeezerTasteReader.read()
                save(taste, as: "taste.json")
            } catch {
                self.error = error.localizedDescription
            }
        }
        updateMatches()
        await findArtists()
        updateMatches()
    }

    /// Asks Deezer for the artists of the concerts in the city that it does not know yet:
    /// first the whole names, then the parts of names that Deezer does not know.
    private func findArtists() async {
        let now = Date()
        func isFresh(_ name: String) -> Bool {
            infos[Normalizer.key(name)].map {
                $0.version == ArtistInfo.currentVersion && now.timeIntervalSince($0.loadedAt) < Self.artistMaxAge
            } ?? false
        }
        let groups = upcomingInCity.filter { !$0.isCanceled }.flatMap(\.artistNameGroups)
        var total = 0
        var done = 0
        for pass in 0..<2 {
            var names: [String] = []
            var seen = Set<String>()
            for group in groups {
                let candidates: [String]
                if pass == 0 {
                    candidates = [group[0]]
                } else {
                    // The parts, when Deezer does not know the whole name
                    guard group.count > 1, let whole = infos[Normalizer.key(group[0])], whole.artist == nil else { continue }
                    candidates = Array(group.dropFirst())
                }
                for name in candidates where !isFresh(name) && seen.insert(Normalizer.key(name)).inserted {
                    names.append(name)
                }
            }
            total += names.count
            for name in names {
                activity = .findingArtists(done: done, total: total)
                do {
                    infos[Normalizer.key(name)] = try await DeezerArtistReader.info(for: name)
                } catch {
                    // Deezer refuses for now: try again at the next reading.
                    break
                }
                done += 1
                // Now and then: the list shows the first results while the rest comes.
                if done % 20 == 0 {
                    updateMatches()
                    saveInfos()
                }
            }
        }
        saveInfos()
    }

    // MARK: Playing

    /// Plays the most played tracks of the artists of the concerts in Deezer, right after
    /// the track that plays now. The queue of the user stays.
    func play(_ concerts: [Concert], perArtist: Int) {
        let ids = concerts.flatMap { ConcertMatcher.topTracks(of: $0, infos: infos, perArtist: perArtist) }
            .map(String.init)
        guard !ids.isEmpty else {
            playError = "Deezer has no tracks of this artist."
            return
        }
        let feeds = FeedStore.shared
        guard feeds.service == .deezer, let webView = feeds.serviceWebView?() else {
            playError = "Open Deezer in the web player to play the artists of the concerts."
            return
        }
        playError = nil
        Task {
            do {
                try await DeezerPlayNow.play(Array(ids.prefix(200)), in: webView)
            } catch {
                playError = error.localizedDescription
            }
        }
    }

    /// The concert can play: Deezer knows tracks of its artists
    func canPlay(_ concert: Concert) -> Bool {
        !ConcertMatcher.topTracks(of: concert, infos: infos, perArtist: 1).isEmpty
    }

    // MARK: Files

    private func saveInfos() {
        // Only the artists of coming concerts in any city stay.
        let today = Self.today
        var keep = Set<String>()
        for concert in concerts where concert.isUpcoming(from: today) {
            for group in concert.artistNameGroups { group.forEach { keep.insert(Normalizer.key($0)) } }
        }
        infos = infos.filter { keep.contains($0.key) }
        save(infos, as: "concert-artists.json")
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, as name: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            print("Streamlet: cannot save \(name): \(error.localizedDescription)")
        }
    }
}

/// Reads the concert calendar of Byte FM. The site has a bot check: the page passes it,
/// then the page asks its own API for the concerts.
enum ByteFMReader {
    @MainActor static func read() async throws -> Data {
        let value = try await HiddenPage().run(ByteFMConcerts.pageURL, script: """
            if (document.title.startsWith('Just a moment')) return null;
            const response = await fetch(path, { headers: { 'Accept': 'application/json' } });
            if (!response.ok) return null;
            const text = await response.text();
            return text.startsWith('[') ? text : null;
            """, arguments: ["path": ByteFMConcerts.apiPath])
        guard let text = value as? String else { throw HiddenPage.NoAnswer(site: "Byte FM") }
        return Data(text.utf8)
    }
}

/// Reads the favorite songs and the favorite artists of the user from Deezer's own
/// gateway, as its web player does. A small page of the site is enough for the cookies.
enum DeezerTasteReader {
    struct SignedOut: LocalizedError {
        var errorDescription: String? { "Sign in to Deezer to compare the concerts with your favorites." }
    }

    @MainActor static func read() async throws -> Taste {
        let value = try await HiddenPage().run(URL(string: "https://www.deezer.com/robots.txt")!, script: script)
        guard let result = value as? [String: Any] else { throw HiddenPage.NoAnswer(site: "Deezer") }
        if result["signedOut"] as? Bool == true { throw SignedOut() }
        var artists: [Int: Taste.Artist] = [:]
        for item in result["artists"] as? [[String: Any]] ?? [] {
            guard let id = Int("\(item["id"] ?? "")"), id > 0, let name = PlayerState.validText(item["name"]) else { continue }
            artists[id] = Taste.Artist(name: name, songs: item["songs"] as? Int ?? 0, isFavorite: item["favorite"] as? Bool ?? false)
        }
        return Taste(artists: artists, loadedAt: Date())
    }

    private static let script = #"""
    async function gateway(method, body, token) {
        const response = await fetch('/ajax/gw-light.php?method=' + method + '&input=3&api_version=1.0&api_token=' +
            encodeURIComponent(token), { method: 'POST', credentials: 'include', body: JSON.stringify(body) });
        if (!response.ok) throw new Error('Deezer answered with HTTP ' + response.status);
        const answer = await response.json();
        const error = answer && answer.error && Object.values(answer.error)[0];
        if (error) throw new Error(String(error));
        return answer.results;
    }
    const user = (await gateway('deezer.getUserData', {}, '')) || {};
    const userID = String(user.USER && user.USER.USER_ID || '');
    if (!user.checkForm || !(Number(userID) > 0)) return { signedOut: true };
    const token = user.checkForm;
    const artists = {};
    function add(id, name) {
        id = String(id || '');
        if (!id || !name) return null;
        return artists[id] = artists[id] || { id: id, name: String(name), songs: 0, favorite: false };
    }
    // The favorite songs: the playlist "Loved Tracks"
    const loved = user.USER.LOVEDTRACKS_ID;
    for (let start = 0; loved && start < 20000; start += 2000) {
        const page = await gateway('playlist.getSongs', { playlist_id: loved, start: start, nb: 2000 }, token);
        const songs = (page && page.data) || [];
        songs.forEach(function(song) {
            (song.ARTISTS && song.ARTISTS.length ? song.ARTISTS : [{ ART_ID: song.ART_ID, ART_NAME: song.ART_NAME }])
                .forEach(function(artist) { const entry = add(artist.ART_ID, artist.ART_NAME); if (entry) entry.songs += 1; });
        });
        if (songs.length < 2000) break;
    }
    // The favorite artists
    const profile = await gateway('deezer.pageProfile', { USER_ID: userID, tab: 'artists', nb: 2000 }, token);
    const favorites = (profile && profile.TAB && profile.TAB.artists && profile.TAB.artists.data) || [];
    favorites.forEach(function(artist) { const entry = add(artist.ART_ID, artist.ART_NAME); if (entry) entry.favorite = true; });
    return { artists: Object.values(artists) };
    """#
}

/// Asks the public Deezer API, without cookies, for an artist and its related artists.
/// The API allows 50 requests in 5 seconds: Streamlet waits between the requests.
enum DeezerArtistReader {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpAdditionalHeaders = ["User-Agent": ServiceWebView.Coordinator.userAgent]
        return URLSession(configuration: configuration)
    }()

    static func info(for name: String) async throws -> ArtistInfo {
        guard let artist = try await DeezerArtistAPI.parseSearch(get(DeezerArtistAPI.searchURL(name)), name: name) else {
            return ArtistInfo(artist: nil, loadedAt: Date())
        }
        let related = try await DeezerArtistAPI.parseRelated(get(DeezerArtistAPI.relatedURL(artist.id)))
        let top = try await DeezerArtistAPI.parseTop(get(DeezerArtistAPI.topURL(artist.id)))
        var genres: [String] = []
        if let album = top.album {
            genres = try await DeezerArtistAPI.parseGenres(get(DeezerArtistAPI.albumURL(album)))
        }
        return ArtistInfo(artist: artist, related: related, topTracks: top.tracks, genres: genres, loadedAt: Date())
    }

    private static func get(_ url: URL) async throws -> Data {
        for attempt in 0..<3 {
            try await Task.sleep(nanoseconds: 150_000_000)
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            // Too many requests: wait, then try again.
            if data.count < 300, String(decoding: data, as: UTF8.self).contains("\"code\":4") {
                try await Task.sleep(nanoseconds: UInt64(5 + attempt * 5) * 1_000_000_000)
                continue
            }
            return data
        }
        throw DeezerArtistAPI.QuotaError()
    }
}

#if DEBUG
extension ConcertStore {
    /// `--read-concerts [city]`: reads the concert calendar of Byte FM, prints the concerts
    /// of the city and quits.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--read-concerts") else { return }
        let city = index + 1 < args.count ? args[index + 1] : nil
        Task { @MainActor in
            let start = Date()
            do {
                let concerts = try ByteFMConcerts.parse(try await ByteFMReader.read())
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

/// Plays tracks in Deezer's web player at once: after the track that plays now, so the
/// queue of the user stays. Without a queue, the tracks become the queue.
enum DeezerPlayNow {
    @MainActor static func play(_ ids: [String], in webView: WKWebView) async throws {
        guard let host = webView.url?.host, ServiceID.forHost(host) == .deezer else {
            throw ServiceQueue.QueueError.noPage
        }
        let value = try await webView.callAsyncJavaScript(script, arguments: ["ids": ids], in: nil, contentWorld: .page)
        if let message = PlayerState.validText((value as? [String: Any])?["error"]) {
            throw ServiceQueue.QueueError.page(message)
        }
    }

    /// `addNextTracks` and `playTrackAtIndex` are what Deezer's own "Play next" and a
    /// click on a track in the queue do. They need the full track data from the gateway.
    private static let script = #"""
    const player = window.dzPlayer;
    if (!player || typeof player.addNextTracks !== 'function' || typeof player.playTrackAtIndex !== 'function') {
        return { error: 'The Deezer player is not ready. Wait until the page has loaded.' };
    }
    async function gateway(method, body, token) {
        const response = await fetch('/ajax/gw-light.php?method=' + method + '&input=3&api_version=1.0&api_token=' +
            encodeURIComponent(token), { method: 'POST', credentials: 'include', body: JSON.stringify(body) });
        if (!response.ok) throw new Error('Deezer answered with HTTP ' + response.status);
        return response.json();
    }
    try {
        const user = (await gateway('deezer.getUserData', {}, '')).results || {};
        if (!user.checkForm || !(Number(user.USER && user.USER.USER_ID) > 0)) return { error: 'Sign in to Deezer first.' };
        let tracks = [];
        for (let i = 0; i < ids.length; i += 100) {
            const answer = await gateway('song.getListData', { sng_ids: ids.slice(i, i + 100) }, user.checkForm);
            tracks = tracks.concat((answer.results && answer.results.data) || []);
        }
        // Deezer gives the songs in its own order: back to the order of the ids.
        const byID = {};
        tracks.forEach(function(t) { byID[String(t.SNG_ID)] = t; });
        tracks = ids.map(function(id) { return byID[id]; }).filter(Boolean);
        if (!tracks.length) return { error: 'Deezer has none of these tracks.' };
        const context = { TYPE: 'track_page', ID: String(tracks[0].SNG_ID), CONTEXT_ID: '' };
        const list = player.getTrackList() || [];
        if (!list.length) {
            await player.play({ data: tracks, index: 0, context: context, autoplay: true });
            return { ok: true };
        }
        const current = player.getTrackListIndex();
        player.addNextTracks(tracks, context);
        // The first new track is after the current one.
        for (let i = 0; i < 20 && (player.getTrackList() || []).length < list.length + 1; i++) {
            await new Promise(function(resolve) { setTimeout(resolve, 100); });
        }
        await player.playTrackAtIndex(current + 1);
        return { ok: true };
    } catch (e) {
        return { error: String(e && e.message || e) };
    }
    """#
}
