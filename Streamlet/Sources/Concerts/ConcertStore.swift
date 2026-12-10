import Foundation
import StreamletFeeds
import WebKit

/// The concerts of the sources and the city of the user. The sources are the concert
/// calendar of Byte FM and any pages that the user adds, for example the programmes of venues. The player asks it
/// whether the artist of the current track plays soon in this city. With a Deezer or Spotify
/// account, it also tells which concerts the user can like: artists of favorite songs, or
/// artists that Deezer finds related to them.
///
/// The data is read when Streamlet starts or the concerts window opens and the last
/// reading of a source is old. All of it is saved in Application Support.
@MainActor
final class ConcertStore: ObservableObject {
    #if STREAMLET_BRIDGE
    /// STREAMLET_FRESH_CONCERTS=<folder>: start without saved data and without a city, to see the first start.
    static let shared: ConcertStore = {
        guard let folder = ProcessInfo.processInfo.environment["STREAMLET_FRESH_CONCERTS"] else { return ConcertStore() }
        return ConcertStore(directory: URL(fileURLWithPath: folder, isDirectory: true), keepsCity: false)
    }()
    #else
    static let shared = ConcertStore()
    #endif

    /// The concerts of all sources that are on, each concert once
    @Published private(set) var concerts: [Concert] = [] { didSet { rebuildIndex() } }
    /// The places where Streamlet reads concerts, in order: of two sources with the same
    /// concert, the first one gives its name and link.
    @Published private(set) var sources: [ConcertSource] = [.byteFM]
    /// The last reading of each source, by source id
    @Published private(set) var readings: [String: SourceReading] = [:]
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

    /// The favorite songs and artists of the user in Deezer and Spotify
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
    /// The sheet of the sources is open in the concerts window
    @Published var showsSources = false
    /// What Streamlet does now, for the status line
    @Published private(set) var activity: Activity?

    enum Activity: Equatable {
        /// done of total pieces, for a source that the language model reads
        case readingSource(id: String, name: String, done: Int, total: Int)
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

    /// What Streamlet read from a source
    struct SourceReading: Codable, Equatable {
        var concerts: [Concert] = []
        var loadedAt: Date?
        var error: String?
        /// schema.org data or the language model, for pages
        var method: String?
        /// The time ran out before the model read the whole page: the next reading goes on.
        var isCut = false
        /// What the language model read, by entry of the page
        var cache: ConcertModelReader.Cache?
    }

    private struct SavedSources: Codable {
        var sources: [ConcertSource]
        var readings: [String: SourceReading]
    }

    /// Before the sources: the concerts of Byte FM
    private struct SavedConcerts: Codable {
        var concerts: [Concert]
        var loadedAt: Date
    }

    /// The language model reads one page this long at one time. A page with more entries
    /// gets the rest at the next reading: what the model read stays.
    static let modelTimeLimit: TimeInterval = 10 * 60

    /// - Parameter keepsCity: false to start without the saved city
    init(directory: URL? = nil, keepsCity: Bool = true) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        // Without the observer: it would read the concerts before the saved data is there.
        _city = Published(initialValue: keepsCity ? UserDefaults.standard.string(forKey: Self.cityKey) : nil)
        if let saved: SavedSources = load("concert-sources.json") {
            sources = saved.sources
            readings = saved.readings
        } else if let saved: SavedConcerts = load("concerts.json") {
            readings[ConcertSource.byteFM.id] = SourceReading(concerts: saved.concerts, loadedAt: saved.loadedAt, method: "adapter")
        }
        concerts = mergedConcerts()
        taste = load("taste.json")
        infos = load("concert-artists.json") ?? [:]
        rebuildIndex()
        updateMatches()
    }

    private func rebuildIndex() {
        index = ConcertIndex(concerts: concerts, city: city)
    }

    static var today: String { Concert.dayString(Date()) }

    /// The concerts of the sources that are on, each concert once
    private func mergedConcerts() -> [Concert] {
        ConcertMerge.merged(sources.filter(\.isEnabled).map { readings[$0.id]?.concerts ?? [] })
    }

    /// The last time that Streamlet read a source
    var loadedAt: Date? {
        sources.filter(\.isEnabled).compactMap { readings[$0.id]?.loadedAt }.max()
    }

    // MARK: Sources

    /// Adds a page that lists concerts in a city, and reads it. Returns why it cannot.
    func addSource(_ text: String, city: String) -> String? {
        guard let url = ConcertSource.pageURL(from: text) else { return "This is not the address of a web page." }
        if sources.contains(where: { $0.url == url }) { return "This page is in the list." }
        let city = city.trimmingCharacters(in: .whitespaces)
        guard !city.isEmpty else { return "Give the city of the concerts." }
        var source = ConcertSource(url: url, name: "", city: city)
        // The first reading gives the name of the site.
        source.name = source.host
        sources.append(source)
        saveSources()
        // The first page of a user whose city is not in the list: its city becomes the city.
        if self.city == nil { self.city = city }
        run(sources: [source.id], taste: false)
        return nil
    }

    func renameSource(_ id: String, _ name: String) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        let old = sources[index].name
        sources[index].name = name.isEmpty ? sources[index].host : name
        guard sources[index].name != old else { return }
        // The concerts at the venue of the page take the new name at once.
        if var reading = readings[id] {
            for i in reading.concerts.indices where reading.concerts[i].venue == old {
                reading.concerts[i].venue = sources[index].name
            }
            readings[id] = reading
        }
        sourcesChanged()
    }

    func removeSource(_ id: String) {
        guard id != ConcertSource.byteFM.id else { return }
        sources.removeAll { $0.id == id }
        readings[id] = nil
        sourcesChanged()
    }

    func setEnabled(_ id: String, _ isEnabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].isEnabled = isEnabled
        sourcesChanged()
        if isEnabled { refreshIfStale() }
    }

    private func sourcesChanged() {
        saveSources()
        concerts = mergedConcerts()
        updateMatches()
    }

    private func saveSources() {
        save(SavedSources(sources: sources, readings: readings), as: "concert-sources.json")
    }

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

    /// Reads what is old: the sources, the favorites of the user, the artists of the city.
    func refreshIfStale(now: Date = Date()) {
        let old = sources.filter { source in
            guard source.isEnabled else { return false }
            guard let reading = readings[source.id], let loadedAt = reading.loadedAt else { return true }
            return reading.isCut || now.timeIntervalSince(loadedAt) > Self.maxAge
        }
        let tasteOld = taste.map { now.timeIntervalSince($0.loadedAt) > Self.tasteMaxAge } ?? true
        run(sources: Set(old.map(\.id)), taste: tasteOld)
    }

    /// Reads all again. What Deezer knows about the artists stays until it is old.
    func refresh() {
        run(sources: Set(sources.filter(\.isEnabled).map(\.id)), taste: true)
    }

    /// Sources to read when the running reading ends
    private var pendingSources = Set<String>()
    /// The taste is read again when the running reading ends.
    private var pendingTaste = false

    private func run(sources ids: Set<String>, taste readTaste: Bool) {
        guard task == nil else {
            pendingSources.formUnion(ids)
            pendingTaste = pendingTaste || readTaste
            return
        }
        task = Task { [weak self] in
            await self?.work(sources: ids, readTaste: readTaste)
            self?.activity = nil
            self?.task = nil
            if let self, !self.pendingSources.isEmpty || self.pendingTaste {
                let next = self.pendingSources
                let taste = self.pendingTaste
                self.pendingSources = []
                self.pendingTaste = false
                self.run(sources: next, taste: taste)
            }
        }
    }

    private func work(sources ids: Set<String>, readTaste: Bool) async {
        error = nil
        for source in sources where ids.contains(source.id) && source.isEnabled {
            await read(source)
        }
        guard city != nil else { return }
        // Without a Deezer or Spotify account there is nothing to compare, but the pictures
        // of the artists come from Deezer all the same.
        let services = await ServiceLogin.signedIn().intersection([.deezer, .spotify])
        // After a sign-in or a sign-out the taste is read again.
        let servicesChanged = taste?.services != Set(services.map(\.rawValue))
        if services.isEmpty {
            taste = nil
        } else if readTaste || taste == nil || servicesChanged {
            activity = .readingTaste
            var tastes: [Taste] = []
            var errors: [String] = []
            for service in [ServiceID.deezer, .spotify] where services.contains(service) {
                do {
                    var taste = service == .deezer ? try await DeezerTasteReader.read() : try await SpotifyTasteReader.read()
                    taste.services = [service.rawValue]
                    tastes.append(taste)
                } catch {
                    errors.append("\(service.name): \(error.localizedDescription)")
                }
            }
            // When one service fails, the taste of the other counts. When all fail, the old taste stays.
            if let first = tastes.first {
                taste = tastes.dropFirst().reduce(first) { $0.merged(with: $1) }
                save(taste, as: "taste.json")
            }
            if !errors.isEmpty { self.error = errors.joined(separator: " ") }
        }
        updateMatches()
        await findArtists()
        updateMatches()
    }

    /// Reads one source and keeps what it read, or why it cannot.
    private func read(_ source: ConcertSource) async {
        activity = .readingSource(id: source.id, name: source.name, done: 0, total: 0)
        var reading = readings[source.id] ?? SourceReading()
        do {
            switch source.kind {
            case .byteFM:
                reading.concerts = try ByteFMConcerts.parse(try await ByteFMReader.read())
                reading.method = "adapter"
                reading.isCut = false
            case .page:
                let result = try await ConcertPageReader.read(
                    source.url, city: source.city, name: source.name == source.host ? nil : source.name,
                    timeLimit: Self.modelTimeLimit, cache: reading.cache ?? [:]
                ) { [weak self] done, total in
                    self?.activity = .readingSource(id: source.id, name: source.name, done: done, total: total)
                }
                reading.concerts = result.concerts
                reading.method = result.method.rawValue
                reading.isCut = result.isCut
                reading.cache = result.cache.isEmpty ? nil : result.cache
                if let siteName = result.siteName, let index = sources.firstIndex(where: { $0.id == source.id }),
                   sources[index].name == sources[index].host {
                    sources[index].name = siteName
                }
            }
            reading.loadedAt = Date()
            reading.error = nil
        } catch is CancellationError {
            return
        } catch {
            // The concerts of the last reading stay.
            reading.error = error.localizedDescription
            reading.loadedAt = Date()
        }
        // The user can remove the source while Streamlet reads it.
        guard sources.contains(where: { $0.id == source.id }) else { return }
        readings[source.id] = reading
        saveSources()
        concerts = mergedConcerts()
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

    /// Plays the most played tracks of the artists of the concerts in the player: in Deezer
    /// right after the track that plays now, in Spotify after the tracks that the user
    /// queued. The queue of the user stays.
    /// `request` names what the user clicked, for the feedback: a concert id or "all".
    /// A new click replaces the request that is still starting.
    func play(_ concerts: [Concert], perArtist: Int, request: String) {
        let feeds = FeedStore.shared
        guard let service = feeds.service, service == .deezer || service == .spotify,
              let webView = feeds.serviceWebView?() else {
            playError = "Open Deezer or Spotify in the web player to play the artists of the concerts."
            return
        }
        playError = nil
        playTask?.cancel()
        let work: () async throws -> Void
        if service == .spotify {
            // The names as Deezer writes them: the names of the listings can have additions.
            var seen = Set<String>()
            let names = concerts.flatMap { ConcertMatcher.artists(of: $0, infos: infos) }
                .compactMap { $0.info?.artist?.name }
                .filter { seen.insert(Normalizer.key($0)).inserted }
            work = { try await SpotifyPlayNow.play(Array(names.prefix(50)), perArtist: perArtist, in: webView) }
        } else {
            let ids = concerts.flatMap { ConcertMatcher.topTracks(of: $0, infos: infos, perArtist: perArtist) }
                .map(String.init)
            guard !ids.isEmpty else {
                playError = "Deezer has no tracks of this artist."
                return
            }
            work = { try await DeezerPlayNow.play(Array(ids.prefix(200)), in: webView) }
        }
        startingPlay = PlayRequest(id: request, service: service)
        playTask = Task { [weak self] in
            do {
                try await work()
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self?.playError = error.localizedDescription }
            }
            if !Task.isCancelled { self?.startingPlay = nil }
        }
    }

    struct PlayRequest: Equatable {
        /// A concert id, or "all"
        var id: String
        var service: ServiceID
    }

    /// The tracks that start now, for the feedback
    @Published private(set) var startingPlay: PlayRequest?
    private var playTask: Task<Void, Never>?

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

/// Reads the liked songs and the followed artists of the user from Spotify, with the
/// queries of its web player. When the player shows Spotify, the queries run there. Else
/// a hidden page of the web player runs them, with the cookies of the service pages.
enum SpotifyTasteReader {
    @MainActor static func read() async throws -> Taste {
        if let webView = FeedStore.shared.serviceWebView?(), webView.url?.host == "open.spotify.com",
           (try? await webView.callAsyncJavaScript("return !!(window.__streamletSpotify && window.__streamletSpotify.isReady());",
                                                   arguments: [:], in: nil, contentWorld: .page)) as? Bool == true {
            return try await SpotifyLibrary.read(client: SpotifyPage.Client(webView: { webView }))
        }
        let page = HiddenPage()
        defer { page.close() }
        try await page.open(URL(string: "https://open.spotify.com/collection/tracks")!,
                            until: "return window.__streamletSpotify && window.__streamletSpotify.isReady() ? true : null;",
                            startScript: SpotifyPage.script, timeout: 40)
        return try await SpotifyLibrary.read(client: SpotifyPage.Client(webView: { page.webView }))
    }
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
    /// `--read-taste [spotify]`: reads the favorites from Deezer (or Spotify), prints how
    /// many artists and the first ten, and quits.
    private static func readTaste(spotify: Bool) {
        Task { @MainActor in
            let start = Date()
            do {
                let taste = spotify ? try await SpotifyTasteReader.read() : try await DeezerTasteReader.read()
                let artists = taste.byKey.values.sorted { $0.songs > $1.songs }
                print("\(artists.count) artists, \(artists.filter(\.isFavorite).count) followed, "
                      + "\(artists.reduce(0) { $0 + $1.songs }) songs per artist in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
                for artist in artists.prefix(10) { print("  \(artist.songs)\(artist.isFavorite ? " ♥" : "")  \(artist.name)") }
            } catch {
                print("Error: \(error.localizedDescription)")
            }
            exit(0)
        }
    }

    /// `--read-concerts [city]`: reads the concert calendar of Byte FM, prints the concerts
    /// of the city and quits.
    static func runIfRequested() {
        let args = CommandLine.arguments
        if args.contains("--read-taste") { return readTaste(spotify: args.contains("spotify")) }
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

/// Plays the most played tracks of artists in Spotify's web player at once: the first
/// track plays now, the others come next, and the tracks that the user queued stay after
/// them. Spotify searches the tracks by the name of the artist.
@MainActor
enum SpotifyPlayNow {
    /// The URIs of the most played tracks per artist, by `Normalizer.key` of the name
    private static var found: [String: [String]] = [:]
    /// The most tracks per artist that Streamlet keeps
    private static let maxPerArtist = 5

    static func play(_ artists: [String], perArtist: Int, in webView: WKWebView) async throws {
        let uris = try await tracks(of: artists, perArtist: perArtist, in: webView)
        try Task.checkCancellation()
        guard !uris.isEmpty else {
            throw ServiceQueue.QueueError.page(artists.count == 1 ? "Spotify has no tracks of this artist." : "Spotify has no tracks of these artists.")
        }
        let value = try await webView.callAsyncJavaScript(
            "if (!window.__streamletSpotify) return { error: 'Reload the Spotify page.' };" +
            "return await window.__streamletSpotify.playNow(uris);", arguments: ["uris": uris], in: nil, contentWorld: .page)
        if let message = PlayerState.validText((value as? [String: Any])?["error"]) {
            throw ServiceQueue.QueueError.page(message)
        }
    }

    /// Searches some artists at the same time. An artist that Streamlet searched before
    /// needs no search.
    private static func tracks(of artists: [String], perArtist: Int, in webView: WKWebView) async throws -> [String] {
        let adapter = SpotifyAdapter(client: SpotifyPage.Client(webView: { webView }))
        let missing = artists.filter { found[Normalizer.key($0)] == nil }
        var searchError: Error?
        var next = missing.makeIterator()
        try await withThrowingTaskGroup(of: (String, Result<[String], Error>).self) { group in
            func start() {
                guard let artist = next.next() else { return }
                group.addTask { @MainActor in
                    do {
                        let hits = try await adapter.searchTracks(artist)
                        return (artist, .success(SpotifyAdapter.tracks(of: artist, in: hits, count: maxPerArtist)))
                    } catch {
                        return (artist, .failure(error))
                    }
                }
            }
            for _ in 0..<6 { start() }
            while let (artist, result) = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .success(let uris): found[Normalizer.key(artist)] = uris
                case .failure(let error): searchError = error
                }
                start()
            }
        }
        let uris = artists.flatMap { (found[Normalizer.key($0)] ?? []).prefix(perArtist) }
        if uris.isEmpty, let searchError { throw searchError }
        return uris
    }
}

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
