import Foundation

/// A track in the search results of a service.
public struct SearchHit: Codable, Hashable {
    public var artists: [String]
    /// The title as the service shows it, with the version.
    public var title: String
    public var url: URL
    /// How often the track was played, or the service's own rank for it. Only tracks of
    /// the same album and service are compared.
    public var plays: Int?

    public init(artists: [String], title: String, url: URL, plays: Int? = nil) {
        self.artists = artists
        self.title = title
        self.url = url
        self.plays = plays
    }
}

/// Which tracks of an album go to the queue.
public enum AlbumSelection: String, CaseIterable, Codable {
    case all
    case mostPlayed
    case twoMostPlayed

    /// The tracks in album order. Without play counts, the first tracks of the album count.
    public func tracks(of tracks: [SearchHit]) -> [SearchHit] {
        let limit: Int
        switch self {
        case .all: return tracks
        case .mostPlayed: limit = 1
        case .twoMostPlayed: limit = 2
        }
        let chosen = tracks.indices
            .sorted { (tracks[$0].plays ?? -1, -$0) > (tracks[$1].plays ?? -1, -$1) }
            .prefix(limit)
            .sorted()
        return chosen.map { tracks[$0] }
    }
}

/// An album in the search results of a service.
public struct AlbumHit: Codable, Hashable {
    public var artists: [String]
    public var title: String
    public var url: URL
    /// The service's own id, to get the tracks.
    public var id: String

    public init(artists: [String], title: String, url: URL, id: String) {
        self.artists = artists
        self.title = title
        self.url = url
        self.id = id
    }
}

/// Decides whether a search result is the track or album that a page means.
public enum Matcher {
    static let titleThreshold = 0.88
    static let artistThreshold = 0.85

    public static func matches(_ ref: TrackRef, _ hit: SearchHit) -> Bool {
        let wanted = Normalizer.splitTitle(ref.title)
        let found = Normalizer.splitTitle(hit.title)
        guard titlesMatch(wanted.title, found.title) else { return false }
        let wantedVersion = [ref.version, wanted.version].compactMap { $0 }.joined(separator: " ")
        guard Normalizer.versionSignature(wantedVersion) == Normalizer.versionSignature(found.version) else { return false }
        let hitArtists = hit.artists.flatMap(Normalizer.splitArtists) + found.featured
        if ref.artists.isEmpty {
            return contextNames(ref.context, anyOf: hitArtists)
        }
        return artistsMatch(ref.artists + wanted.featured, hitArtists)
    }

    /// The best of the results that match, or nil. When several match, the one whose
    /// version words are closest to the wanted version wins ("Extended Mix" over the radio
    /// edit), then the one the service ranked first.
    public static func best(for ref: TrackRef, in hits: [SearchHit]) -> SearchHit? {
        let wanted = Set(Normalizer.tokens([ref.version, Normalizer.splitTitle(ref.title).version].compactMap { $0 }.joined(separator: " ")))
        var best: (hit: SearchHit, score: Int)?
        for hit in hits where matches(ref, hit) {
            let found = Set(Normalizer.tokens(Normalizer.splitTitle(hit.title).version ?? ""))
            let score = wanted.intersection(found).count * 2 - found.subtracting(wanted).count
            if best == nil || score > best!.score { best = (hit, score) }
        }
        return best?.hit
    }

    public static func matches(_ ref: AlbumRef, _ hit: AlbumHit) -> Bool {
        // Album titles often get extras such as "(Deluxe Edition)": compare without brackets.
        func base(_ title: String) -> String {
            Normalizer.key(title.replacingOccurrences(of: #"\s*[(\[][^()\[\]]*[)\]]"#, with: "", options: .regularExpression))
        }
        guard titlesMatch(base(ref.title), base(hit.title)) else { return false }
        return artistsMatch(ref.artists, hit.artists.flatMap(Normalizer.splitArtists))
    }

    static func titlesMatch(_ a: String, _ b: String) -> Bool {
        let x = Normalizer.key(a), y = Normalizer.key(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Normalizer.similarity(x, y) >= titleThreshold
    }

    /// True when one wanted artist is one of the found artists. A name also counts when
    /// it occurs in a found name as whole words: "Foo" matches "The Foo Band".
    static func artistsMatch(_ wanted: [String], _ found: [String]) -> Bool {
        let wantedKeys = wanted.map(Normalizer.key).filter { !$0.isEmpty }
        let foundKeys = found.map(Normalizer.key).filter { !$0.isEmpty }
        for w in wantedKeys {
            for f in foundKeys {
                if Normalizer.similarity(w, f) >= artistThreshold || Normalizer.containsWords(f, w) {
                    return true
                }
            }
        }
        return false
    }

    /// For tracks without a clear artist: one of the found artists occurs in the text
    /// around the track.
    static func contextNames(_ context: String?, anyOf artists: [String]) -> Bool {
        guard let context else { return false }
        let text = Normalizer.key(context)
        return artists.map(Normalizer.key).contains { $0.count >= 2 && Normalizer.containsWords(text, $0) }
    }
}
