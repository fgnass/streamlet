import Foundation
import StreamletFeeds

/// The queue of tracks from web pages, and where they are in the open service.
/// Entries do not belong to a service: they are found in the open service when needed,
/// and the result is cached. Both are saved in Application Support.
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
    /// The service that is open now.
    @Published var service: ServiceID? {
        didSet {
            guard service != oldValue else { return }
            failedIDs = []
            resolvePending()
        }
    }

    /// Opens a URL in the web player. The app sets it.
    var open: ((URL) -> Void)?

    private let directory: URL
    private var resolveTask: Task<Void, Never>?

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        entries = load([QueueEntry].self, from: "queue.json") ?? []
        cache = load(ResolverCache.self, from: "resolver-cache.json") ?? ResolverCache()
    }

    // MARK: Queue

    /// Adds the tracks of a page. Items that wait in the queue already are not added again.
    /// Returns the number of new entries.
    @discardableResult
    func add(_ candidates: [Candidate], from origin: Origin) -> Int {
        let waiting = Set(entries.filter { !$0.played }.map(\.item))
        var seen = Set<QueueItem>()
        let new = candidates.compactMap { candidate -> QueueEntry? in
            guard !waiting.contains(candidate.item), seen.insert(candidate.item).inserted else { return nil }
            var entryOrigin = origin
            entryOrigin.offset = candidate.offset
            return QueueEntry(item: candidate.item, knownLinks: candidate.knownLinks, origin: entryOrigin)
        }
        entries += new
        saveQueue()
        resolvePending()
        return new.count
    }

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        saveQueue()
    }

    func removePlayed() {
        entries.removeAll(where: \.played)
        saveQueue()
    }

    func removeAll() {
        entries = []
        saveQueue()
    }

    /// Opens the entry in the web player.
    func play(_ entry: QueueEntry) {
        guard case .found(let url, _) = state(of: entry) else { return }
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index].played = true
            saveQueue()
        }
        open?(url)
    }

    // MARK: Resolving

    func state(of entry: QueueEntry) -> ResolveState {
        guard let service else { return .unsupported }
        if let link = entry.knownLinks.first(where: { $0.service == service }) {
            return .found(link.url, trackCount: nil)
        }
        switch cache.result(for: entry.item, service: service) {
        case .track(let hit): return .found(hit.url, trackCount: nil)
        case .album(let album, let tracks): return .found(album.url, trackCount: tracks.count)
        case .notFound: return .notFound
        case nil: break
        }
        if Self.adapter(for: service) == nil { return .unsupported }
        if resolvingID == entry.id { return .resolving }
        return failedIDs.contains(entry.id) ? .failed : .pending
    }

    private static func adapter(for service: ServiceID) -> SearchAdapter? {
        switch service {
        case .deezer: return DeezerAdapter()
        case .youtubeMusic, .spotify: return nil
        }
    }

    /// Finds the waiting entries in the open service, one after the other.
    func resolvePending() {
        guard resolveTask == nil else { return }
        resolveTask = Task { [weak self] in
            while let self, let service = self.service, let adapter = Self.adapter(for: service),
                  let entry = self.entries.first(where: { !$0.played && self.state(of: $0) == .pending }) {
                self.resolvingID = entry.id
                let result = await Self.resolve(entry.item, with: Resolver(adapter: adapter))
                self.resolvingID = nil
                // The service can change during the search: the result belongs to the old one.
                guard self.service == service else { continue }
                if let result {
                    self.cache.store(result, for: entry.item, service: service)
                    self.saveCache()
                } else {
                    self.failedIDs.insert(entry.id)
                }
                // Deezer allows 50 requests in 5 seconds. A track takes up to four.
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            self?.resolveTask = nil
        }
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
