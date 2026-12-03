import Foundation

/// Remembers what each service found for a track or album, also when it found nothing.
/// The key is the normalized artist, title and version, so the same song from two
/// pages is searched only once.
public struct ResolverCache: Codable, Equatable {
    public enum Result: Codable, Equatable {
        case track(SearchHit)
        case album(AlbumHit, tracks: [SearchHit])
        case notFound
    }

    public struct Entry: Codable, Equatable {
        public var result: Result
        public var date: Date
    }

    /// How long "not found" stays valid. Services add music, so search again later.
    public static let notFoundLifetime: TimeInterval = 7 * 24 * 3600

    private var entries: [String: Entry] = [:]
    /// nil for caches from before version 2
    private var version: Int?

    public init() {
        version = Self.currentVersion
    }

    /// Version 2 knows how often the tracks of an album were played, version 3 has covers.
    static let currentVersion = 3

    /// Results from older caches are searched again; "not found" stays. Returns true when
    /// the cache changed.
    public mutating func upgrade() -> Bool {
        guard version ?? 1 < Self.currentVersion else { return false }
        entries = entries.filter { $0.value.result == .notFound }
        version = Self.currentVersion
        return true
    }

    public static func key(for item: QueueItem, service: ServiceID) -> String {
        switch item {
        case .track(let readings):
            guard let ref = readings.first else { return service.rawValue }
            let artists = ref.artists.map(Normalizer.key).sorted().joined(separator: ",")
            let version = Normalizer.versionSignature(ref.version).sorted().joined(separator: " ")
            let context = ref.artists.isEmpty ? "|" + Normalizer.key(ref.context ?? "") : ""
            return [service.rawValue, "track", artists, Normalizer.key(ref.title), version].joined(separator: "|") + context
        case .album(let album):
            let artists = album.artists.map(Normalizer.key).sorted().joined(separator: ",")
            return [service.rawValue, "album", artists, Normalizer.key(album.title)].joined(separator: "|")
        }
    }

    /// The stored result, or nil when there is none or "not found" is too old.
    public func result(for item: QueueItem, service: ServiceID, now: Date = Date()) -> Result? {
        guard let entry = entries[Self.key(for: item, service: service)] else { return nil }
        if entry.result == .notFound, now.timeIntervalSince(entry.date) > Self.notFoundLifetime { return nil }
        return entry.result
    }

    public mutating func store(_ result: Result, for item: QueueItem, service: ServiceID, now: Date = Date()) {
        entries[Self.key(for: item, service: service)] = Entry(result: result, date: now)
    }

    public var count: Int { entries.count }
}
