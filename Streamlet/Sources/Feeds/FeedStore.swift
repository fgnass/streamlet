import Foundation
import StreamletFeeds
import WebKit

/// The list of tracks from web pages, and where they are in the open service.
/// Entries do not belong to a service: they are found in the open service when needed,
/// and the result is cached. From the list, they go into the queue of the service's
/// own player. List and cache are saved in Application Support.
@MainActor
final class FeedStore: ObservableObject {
    static let shared = FeedStore()

    enum ResolveState: Equatable {
        /// The open service has no search that Streamlet can use.
        case unsupported
        case pending
        case resolving
        case found(URL, trackCount: Int?)
        case notFound
        /// The search failed, for example without a network. It is tried again later.
        case failed
    }

    @Published private(set) var entries: [QueueEntry] = []
    @Published private(set) var cache = ResolverCache()
    @Published private(set) var resolvingID: UUID?
    @Published private(set) var failedIDs: Set<UUID> = []
    /// The last problem when tracks went to the service, for the window to show.
    @Published var sendError: String?
    /// Which tracks of an album go to the queue. Saved in the user defaults.
    /// The open service has a "Streamlet" playlist that Streamlet can add to.
    var canAddToPlaylist: Bool { service.map(ServicePlaylist.supports) ?? false }

    @Published var albumSelection: AlbumSelection {
        didSet { UserDefaults.standard.set(albumSelection.rawValue, forKey: "albumSelection") }
    }
    /// Items that the window shows outside the list: the preview or a source. They are
    /// searched after the entries that wait for the queue, so they show covers and are
    /// found when they are added.
    @Published var shownItems: [QueueItem] = [] {
        didSet {
            guard shownItems != oldValue else { return }
            failedShownItems = []
            resolvePending()
        }
    }
    private var failedShownItems = Set<QueueItem>()
    /// Failed searches per item. A search fails also while the page of the service still
    /// starts, so it is tried a few times before the item counts as failed.
    private var failures: [QueueItem: Int] = [:]
    /// The service that is open now.
    @Published var service: ServiceID? {
        didSet {
            guard service != oldValue else { return }
            failedIDs = []
            failures = [:]
            resolvePending()
        }
    }

    /// The services that the user is signed in to, or nil before Streamlet looked.
    @Published private(set) var signedIn: Set<ServiceID>?

    /// Opens the web player of another service. The app sets it.
    var switchService: ((ServiceID) -> Void)?
    /// Brings the window of the web player to the front, so the user sees the queue grow.
    /// The app sets it.
    var showPlayer: (() -> Void)?
    /// True while the web player plays. The app sets it.
    var isPlaying: () -> Bool = { false }
    /// The web view of the service page. The app sets it.
    var serviceWebView: (() -> WKWebView?)?

    private let directory: URL
    private var resolveTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        albumSelection = UserDefaults.standard.string(forKey: "albumSelection").flatMap(AlbumSelection.init) ?? .all
        // The entries are only a buffer for sending: tracks that never went to a queue
        // and do not wait for one (from the list of older versions) are dropped.
        let saved = load([QueueEntry].self, from: "queue.json") ?? []
        entries = saved.filter { $0.sendTo != nil || !$0.sentTo.isEmpty || !$0.inPlaylist.isEmpty }
        cache = load(ResolverCache.self, from: "resolver-cache.json") ?? ResolverCache()
        if cache.upgrade() { saveCache() }
        if entries.count != saved.count { saveQueue() }
    }

    var canSend: Bool { service.map(ServiceQueue.supports) ?? false }

    /// Looks again which services the user is signed in to.
    func refreshSignIns() {
        Task { signedIn = await ServiceLogin.signedIn() }
    }

    /// The entry is in the queue or the playlist of the open service.
    func isSent(_ entry: QueueEntry) -> Bool {
        service.map { entry.sentTo.contains($0) || entry.inPlaylist.contains($0) } ?? false
    }

    /// The entry goes to the open service when it is found.
    func isWaiting(_ entry: QueueEntry) -> Bool {
        guard let service, entry.sendTo == service else { return false }
        return !entry.isDone(entry.destination, in: service)
    }

    // MARK: Adding

    /// Adds the tracks of a page. Items that are known already are not added again.
    /// With a destination, all of them go there in the open service. Returns the new entries.
    @discardableResult
    func add(_ candidates: [Candidate], from origin: Origin, to destination: Destination? = nil) -> [QueueEntry] {
        let known = Set(entries.map(\.item))
        let target = destination == nil ? nil : service
        // The queue is in the player: the user sees it grow. A playlist changes in the account.
        if target != nil, destination == .queue { showPlayer?() }
        let destination = destination ?? .queue
        var seen = Set<QueueItem>()
        let new = candidates.compactMap { candidate -> QueueEntry? in
            guard !known.contains(candidate.item), seen.insert(candidate.item).inserted else { return nil }
            var entryOrigin = origin
            entryOrigin.offset = candidate.offset
            return QueueEntry(item: candidate.item, knownLinks: candidate.knownLinks, origin: entryOrigin,
                              sendTo: target, destination: destination)
        }
        entries += new
        // Items that were known already go there too.
        if let target {
            let items = Set(candidates.map(\.item))
            for index in entries.indices
            where !entries[index].isDone(destination, in: target) && items.contains(entries[index].item) {
                entries[index].sendTo = target
                entries[index].destination = destination
                // A search that failed before gets a new try.
                failedIDs.remove(entries[index].id)
            }
        }
        saveQueue()
        resolvePending()
        sendReady()
        return new
    }

    // MARK: Sending to the service

    /// The entries go into the service's queue, in list order, each as soon as it is found.
    func send(_ ids: Set<UUID>) {
        guard canSend, let service else { return }
        showPlayer?()
        sendError = nil
        for index in entries.indices where ids.contains(entries[index].id) && !entries[index].sentTo.contains(service) {
            entries[index].sendTo = service
            entries[index].destination = .queue
        }
        // A search that failed before, for example while the page was loading, gets a new try.
        failedIDs.subtract(ids)
        saveQueue()
        resolvePending()
        sendReady()
    }

    /// Sends the waiting entries up to the first one that is still being searched.
    /// The order of the list stays the order in the service's queue.
    private func sendReady() {
        guard sendTask == nil, let service, ServiceQueue.supports(service) else { return }
        var ready: [Int] = []
        for index in entries.indices where isWaiting(entries[index]) {
            switch state(of: entries[index]) {
            case .pending, .resolving: break
            default:
                ready.append(index)
                continue
            }
            break
        }
        guard let first = ready.first else { return }
        // One destination at a time, in list order.
        let destination = entries[first].destination
        let sending = ready.map { entries[$0] }.prefix { $0.destination == destination }.map { $0 }
        let ids = sending.flatMap { entry in result(of: entry, service: service).map { ServiceQueue.trackIDs(for: $0, service: service, albums: albumSelection) } ?? [] }
        sendTask = Task { [weak self] in
            guard let self else { return }
            do {
                if !ids.isEmpty {
                    switch destination {
                    case .queue: _ = try await ServiceQueue.add(ids, service: service, in: self.serviceWebView?())
                    case .playlist: try await ServicePlaylist.add(ids, service: service, in: self.serviceWebView?())
                    }
                }
                self.finishSending(sending, to: service, destination: destination, sent: true)
            } catch {
                self.sendError = error.localizedDescription
                self.finishSending(sending, to: service, destination: destination, sent: false)
            }
            self.sendTask = nil
            // More entries can be ready now.
            if self.sendError == nil { self.sendReady() }
        }
    }

    /// Found entries are sent. Entries that were not found, or that failed, stay in the list.
    private func finishSending(_ sending: [QueueEntry], to service: ServiceID, destination: Destination, sent: Bool) {
        let found = Set(sending.filter { state(of: $0).isFound }.map(\.id))
        let ids = Set(sending.map(\.id))
        for index in entries.indices where ids.contains(entries[index].id) {
            entries[index].sendTo = nil
            guard sent, found.contains(entries[index].id) else { continue }
            switch destination {
            case .queue: entries[index].sentTo.insert(service)
            case .playlist: entries[index].inPlaylist.insert(service)
            }
        }
        saveQueue()
    }

    // MARK: Resolving

    private func result(of entry: QueueEntry, service: ServiceID) -> ResolverCache.Result? {
        // A video of YouTube Music plays also on youtube.com.
        let linkService = service == .youtube ? .youtubeMusic : service
        if let link = entry.knownLinks.first(where: { $0.service == linkService }) {
            return .track(SearchHit(artists: [], title: "", url: link.url))
        }
        return cache.result(for: entry.item, service: service)
    }

    /// The cover that the open service has for the entry.
    func artwork(of entry: QueueEntry) -> URL? {
        artwork(of: entry.item)
    }

    func artwork(of item: QueueItem) -> URL? {
        guard let service else { return nil }
        switch cache.result(for: item, service: service) {
        case .track(let hit): return hit.artwork
        case .album(let album, let tracks): return album.artwork ?? tracks.first?.artwork
        case .notFound, nil: return nil
        }
    }

    /// True when the open service does not have the item. The import window hides such
    /// items: they cannot go to the queue, and often they are not music at all.
    func isNotFound(_ item: QueueItem) -> Bool {
        guard let service else { return false }
        return cache.result(for: item, service: service) == .notFound
    }

    /// The candidates without those that the open service does not have
    func available(_ candidates: [Candidate]) -> [Candidate] {
        candidates.filter { !isNotFound($0.item) }
    }

    func state(of entry: QueueEntry) -> ResolveState {
        guard let service else { return .unsupported }
        switch result(of: entry, service: service) {
        case .track(let hit): return .found(hit.url, trackCount: nil)
        case .album(let album, let tracks): return .found(album.url, trackCount: albumSelection.tracks(of: tracks).count)
        case .notFound: return .notFound
        case nil: break
        }
        if adapter(for: service) == nil { return .unsupported }
        if resolvingID == entry.id { return .resolving }
        return failedIDs.contains(entry.id) ? .failed : .pending
    }

    private func adapter(for service: ServiceID) -> SearchAdapter? {
        switch service {
        case .deezer: return DeezerAdapter()
        case .spotify:
            // Spotify is searched in its open page, with the player's own queries.
            let webView = serviceWebView
            return SpotifyAdapter(client: SpotifyPage.Client { webView?() })
        case .youtubeMusic:
            let webView = serviceWebView
            return YouTubeMusicAdapter(client: YouTubeMusicPage.Client { webView?() })
        case .youtube:
            // youtube.com has no search for songs and albums. It asks YouTube Music.
            let webView = serviceWebView
            return YouTubeMusicAdapter(client: YouTubePage.Client { webView?() })
        }
    }

    /// Finds the entries that are not sent yet in the open service, one after the other.
    func resolvePending() {
        guard resolveTask == nil else { return }
        resolveTask = Task { [weak self] in
            while let self, let service = self.service, let adapter = self.adapter(for: service),
                  let next = self.nextToResolve() {
                self.resolvingID = next.entryID
                let result = await Self.resolve(next.item, with: Resolver(adapter: adapter))
                self.resolvingID = nil
                // The service can change during the search: the result belongs to the old one.
                guard self.service == service else { continue }
                if let result {
                    self.failures[next.item] = nil
                    self.cache.store(result, for: next.item, service: service)
                    self.saveCache()
                } else if self.failures[next.item, default: 0] < 3 {
                    self.failures[next.item, default: 0] += 1
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    continue
                } else if let id = next.entryID {
                    self.failedIDs.insert(id)
                } else {
                    self.failedShownItems.insert(next.item)
                }
                self.sendReady()
                // Deezer allows 50 requests in 5 seconds. A track takes up to four searches.
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            self?.resolveTask = nil
            self?.sendReady()
        }
    }

    /// Entries that wait to be sent come first, then the items on the screen, then the
    /// other entries in list order.
    private func nextToResolve() -> (item: QueueItem, entryID: UUID?)? {
        let open = entries.filter { !isSent($0) && state(of: $0) == .pending }
        if let entry = open.first(where: isWaiting) { return (entry.item, entry.id) }
        if let service, let item = shownItems.prefix(200).first(where: {
            !failedShownItems.contains($0) && cache.result(for: $0, service: service) == nil
        }) {
            return (item, nil)
        }
        return open.first.map { ($0.item, $0.id) }
    }

    /// The result for the cache, or nil when the search failed.
    private nonisolated static func resolve(_ item: QueueItem, with resolver: Resolver) async -> ResolverCache.Result? {
        do {
            switch item {
            case .track(let readings):
                return try await resolver.resolveTrack(readings).map { .track($0) } ?? .notFound
            case .album(let album):
                return try await resolver.resolveAlbum(album).map { .album($0.album, tracks: $0.tracks) } ?? .notFound
            }
        } catch {
            return nil
        }
    }

    // MARK: Files

    private func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            print("Streamlet: cannot save \(name): \(error.localizedDescription)")
        }
    }

    private func saveQueue() { save(entries, to: "queue.json") }
    private func saveCache() { save(cache, to: "resolver-cache.json") }
}

extension FeedStore.ResolveState {
    var isFound: Bool {
        if case .found = self { return true }
        return false
    }
}
