import Foundation

/// A concert from a concert listing, for example the concert calendar of Byte FM.
public struct Concert: Codable, Hashable, Identifiable {
    /// Unique in all sources: the source and its own id
    public var id: String
    /// The name as the listing gives it. It can name more than one artist, for example
    /// "Charlotte Adigéry & Bolis Pupul" or "Some Fest 2027 (Artist A, Artist B u. a.)".
    public var name: String
    /// The first day, as "yyyy-MM-dd" in local time
    public var day: String
    /// The last day of a festival, or nil
    public var lastDay: String?
    public var city: String
    public var venue: String
    public var isCanceled: Bool
    /// A page about the artist or the concert, when the listing has one
    public var link: URL?

    public init(id: String, name: String, day: String, lastDay: String? = nil, city: String, venue: String,
                isCanceled: Bool = false, link: URL? = nil) {
        self.id = id
        self.name = name
        self.day = day
        self.lastDay = lastDay
        self.city = city
        self.venue = venue
        self.isCanceled = isCanceled
        self.link = link
    }

    /// The concert is on this day or later. A festival counts until its last day.
    public func isUpcoming(from today: String) -> Bool {
        (lastDay ?? day) >= today
    }

    /// The artists that the name gives, as `Normalizer.key` values.
    /// "Acid Fest 2027 (Islandman, Abarra u. a.)" gives the whole name, "islandman" and "abarra".
    public var artistKeys: Set<String> {
        var keys: Set<String> = [Normalizer.key(name)]
        var main = name
        // Names in brackets are the artists of a festival or a support act.
        for match in name.matches(of: #/\(([^)]*)\)/#) {
            main = main.replacingOccurrences(of: String(match.0), with: " ")
            for part in Normalizer.splitArtists(String(match.1)) {
                keys.insert(Normalizer.key(Self.withoutFillWords(part)))
            }
        }
        keys.insert(Normalizer.key(main))
        for part in Normalizer.splitArtists(main) {
            keys.insert(Normalizer.key(part))
        }
        // Very short parts match too much ("DJ", "Me").
        return keys.filter { $0.count >= 3 }
    }

    /// "mit Islandman" -> "Islandman", "Abarra u. a." -> "Abarra"
    private static func withoutFillWords(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*(mit|with|feat\.?|ft\.?|support:?|plus)\s+"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*(u\.\s*a\.|and more|uvm\.?|tba|tbc|etc\.?)\s*$"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
    }

    /// The `Normalizer.key` values of the artists of a track, for example "A, B feat. C".
    public static func trackArtistKeys(_ artist: String) -> Set<String> {
        var keys: Set<String> = [Normalizer.key(artist)]
        for part in Normalizer.splitArtists(artist) { keys.insert(Normalizer.key(part)) }
        return keys.filter { $0.count >= 3 }
    }

    /// "yyyy-MM-dd" of a date in local time
    public static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The date of a "yyyy-MM-dd" string, at the start of that day in local time
    public static func date(of day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// The concerts of one city, found by the artist of a track.
public struct ConcertIndex {
    private var byKey: [String: [Concert]] = [:]

    public init(concerts: [Concert], city: String?) {
        guard let city else { return }
        for concert in concerts where concert.city.caseInsensitiveCompare(city) == .orderedSame && !concert.isCanceled {
            for key in concert.artistKeys { byKey[key, default: []].append(concert) }
        }
        for key in byKey.keys { byKey[key]?.sort { $0.day < $1.day } }
    }

    /// The next concerts of the artists of a track, on `today` or later, in date order.
    public func concerts(forArtist artist: String, today: String) -> [Concert] {
        var seen = Set<String>()
        return Concert.trackArtistKeys(artist)
            .flatMap { byKey[$0] ?? [] }
            .filter { $0.isUpcoming(from: today) && seen.insert($0.id).inserted }
            .sorted { $0.day < $1.day }
    }
}

/// The concert calendar of Byte FM: https://www.byte.fm/api/v1/concerts/
public enum ByteFMConcerts {
    public static let pageURL = URL(string: "https://www.byte.fm/konzerte/")!
    /// The path of the API, from the page: the page has passed the bot check.
    public static let apiPath = "/api/v1/concerts/"

    private struct Entry: Decodable {
        struct Venue: Decodable {
            var city: String?
            var name: String?
        }
        var id: Int
        var name: String
        var date: String
        var date_to: String?
        var canceled: String?
        var name_linked: String?
        var venue: Venue?
    }

    public static func parse(_ data: Data) throws -> [Concert] {
        try JSONDecoder().decode([Entry].self, from: data).compactMap { entry in
            guard Concert.date(of: entry.date) != nil else { return nil }
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let lastDay = entry.date_to.flatMap { Concert.date(of: $0) != nil ? $0 : nil }
            return Concert(
                id: "bytefm-\(entry.id)",
                name: name,
                day: entry.date,
                lastDay: lastDay,
                city: entry.venue?.city?.trimmingCharacters(in: .whitespaces) ?? "",
                venue: entry.venue?.name?.trimmingCharacters(in: .whitespaces) ?? "",
                isCanceled: !(entry.canceled ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
                link: artistLink(entry.name_linked))
        }
    }

    /// `name_linked` holds a link to the artist page when Byte FM has one:
    /// `<a href="/artists/frittenbude/">Frittenbude</a>`
    private static func artistLink(_ html: String?) -> URL? {
        guard let html, let match = html.firstMatch(of: #/href="([^"]+)"/#) else { return nil }
        return URL(string: String(match.1), relativeTo: URL(string: "https://www.byte.fm"))?.absoluteURL
    }
}
