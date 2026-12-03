import Foundation

/// A page that the user reads again and again for new music, for example a blog with a
/// track of the day. Streamlet keeps the tracks of its last reading and remembers which of
/// them the user has seen.
public struct Source: Codable, Identifiable, Hashable {
    public var id: UUID
    public var url: URL
    public var title: String?
    /// The tracks and albums of the last reading, in page order
    public var items: [Candidate]
    /// The items that the user has seen. Only items of the last reading stay in it.
    public var seen: Set<QueueItem>
    public var loadedAt: Date?

    public init(id: UUID = UUID(), url: URL, title: String? = nil) {
        self.id = id
        self.url = url
        self.title = title
        items = []
        seen = []
    }

    /// The items that came after the user looked last time
    public var newItems: [Candidate] {
        items.filter { !seen.contains($0.item) }
    }

    public func isNew(_ item: QueueItem) -> Bool {
        items.contains { $0.item == item } && !seen.contains(item)
    }

    /// Takes the result of a new reading. Seen items that are not on the page any more
    /// are forgotten, so the list does not grow without end.
    public mutating func update(items new: [Candidate], title newTitle: String?, at date: Date) {
        var unique = Set<QueueItem>()
        items = new.filter { unique.insert($0.item).inserted }
        seen.formIntersection(unique)
        // A title that the user or a suggestion gave stays.
        if title == nil, let newTitle { title = Self.shortTitle(newTitle, url: url) }
        loadedAt = date
    }

    public mutating func markSeen<S: Sequence>(_ seenItems: S) where S.Element == QueueItem {
        let current = Set(items.map(\.item))
        seen.formUnion(seenItems.filter(current.contains))
    }

    /// The name of a page without the parts that name the site:
    /// "Die 50 besten Alben – HHV Mag" -> "Die 50 besten Alben". When the site's name comes
    /// first, it is the name of the page: "Garage Flowers – Musings from a pub" -> "Garage Flowers".
    public static func shortTitle(_ title: String, url: URL? = nil) -> String? {
        let clean = Normalizer.clean(title)
        guard !clean.isEmpty else { return nil }
        let site = url.map(siteName) ?? ""
        guard !site.isEmpty else { return clean }
        let marked = [" – ", " — ", " | ", " - "].reduce(clean) { $0.replacingOccurrences(of: $1, with: "\u{1F}") }
        var parts = marked.split(separator: "\u{1F}")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func namesSite(_ part: String) -> Bool {
            let key = String(part.lowercased().filter { $0.isLetter || $0.isNumber })
            return key.count >= 3 && (key.contains(site) || site.contains(key))
        }
        if parts.count > 1, namesSite(parts[0]) { return parts[0] }
        while parts.count > 1, let last = parts.last, namesSite(last) { parts.removeLast() }
        return parts.joined(separator: " – ")
    }

    /// "www.hhv-mag.com" -> "hhvmag", "open.spotify.com" -> "spotify"
    static func siteName(_ url: URL) -> String {
        let labels = (url.host?.lowercased() ?? "").split(separator: ".")
        guard labels.count >= 2 else { return "" }
        return String(labels[labels.count - 2].filter { $0.isLetter || $0.isNumber })
    }

    /// The same page: scheme, "www." and a slash at the end do not count.
    public static func samePage(_ a: URL, _ b: URL) -> Bool {
        key(a) == key(b)
    }

    static func key(_ url: URL) -> String {
        var host = url.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + path + (url.query.map { "?" + $0 } ?? "")
    }
}

/// Pages that are good sources of new music, offered when the user has none yet
public enum SourceSuggestion {
    public static let all: [(title: String, url: URL)] = [
        ("ByteFM Album der Woche", URL(string: "https://www.byte.fm/blog/alben-der-woche/")!),
        ("ByteFM Tracks des Tages", URL(string: "https://www.byte.fm/blog/tracks-des-tages/")!),
        ("KEXP Song of the Day", URL(string: "https://www.kexp.org/podcasts/song-of-the-day/")!),
        ("Bandcamp Daily", URL(string: "https://daily.bandcamp.com/")!),
    ]
}
