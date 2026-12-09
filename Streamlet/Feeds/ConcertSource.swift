import Foundation

/// A place where Streamlet reads concerts: the concert calendar of Byte FM, or any page
/// that lists concerts, for example the programme of a venue.
public struct ConcertSource: Codable, Hashable, Identifiable {
    public enum Kind: String, Codable {
        /// The concert calendar of Byte FM, with an adapter of its own. Each concert has its city.
        case byteFM
        /// Any page: schema.org data or the language model of the Mac reads it.
        case page
    }

    public var id: String
    public var kind: Kind
    public var url: URL
    /// The name to show: the title of the page, else its host
    public var name: String
    /// The city of the concerts of a page. Empty for Byte FM.
    public var city: String
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, kind: Kind = .page, url: URL, name: String, city: String, isEnabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.url = url
        self.name = name
        self.city = city
        self.isEnabled = isEnabled
    }

    public static let byteFM = ConcertSource(id: "bytefm", kind: .byteFM, url: ByteFMConcerts.pageURL,
                                             name: "Byte FM", city: "")

    /// "knusthamburg.de" for "https://www.knusthamburg.de/programm/"
    public var host: String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The name of a site, from the name that it gives itself, else from the title of the
    /// page: "Programme – Club X" is "Club X". Without the city: "Club X Hamburg" is "Club X".
    public static func siteName(declared: String?, title: String?, city: String) -> String? {
        var name = declared?.trimmingCharacters(in: .whitespaces)
        if name?.isEmpty ?? true, let title {
            let parts = title.split(separator: #/\s+(?:–|—|-|\||·|::)\s+/#).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count > 1 {
                // The site name is mostly the last part: "Programme – Club X". When the last part
                // is a word for a programme, the first: "Club X | Programme".
                let words = Set(["programm", "programme", "program", "events", "konzerte", "concerts", "home", "startseite", "termine", "calendar", "kalender"])
                name = [parts.last!, parts.first!].first { !words.contains($0.lowercased()) }
            } else if title.split(separator: " ").count <= 4 {
                name = title
            }
        }
        guard var name, !name.isEmpty else { return nil }
        if !city.isEmpty, name.lowercased().hasSuffix(" " + city.lowercased()) {
            name = String(name.dropLast(city.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        return name.isEmpty || name.lowercased() == city.lowercased() ? nil : name
    }

    /// A page URL from what the user types: "knusthamburg.de/programm" is https.
    public static func pageURL(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), let host = url.host, host.contains(".") else { return nil }
        return url
    }
}

public enum ConcertMerge {
    /// The concerts of all sources, each concert once. A concert of a later list is the
    /// same as one of an earlier list when it is on the same day in the same city with
    /// an artist of the same name. The first list wins: its names and links stay.
    public static func merged(_ lists: [[Concert]]) -> [Concert] {
        var result: [Concert] = []
        var keysByDay: [String: [(index: Int, keys: Set<String>, whole: String)]] = [:]
        for list in lists {
            for concert in list {
                let day = concert.day + "|" + concert.city.lowercased()
                let keys = concert.artistKeys
                let whole = Normalizer.key(concert.name)
                if let same = keysByDay[day]?.first(where: { other in
                    !other.keys.isDisjoint(with: keys) || startsWith(whole, other.whole) || startsWith(other.whole, whole)
                }) {
                    if result[same.index].venue.isEmpty { result[same.index].venue = concert.venue }
                    continue
                }
                keysByDay[day, default: []].append((result.count, keys, whole))
                result.append(concert)
            }
        }
        return result.sorted { $0.day < $1.day }
    }

    /// "erdmobel weihnachtstour 2026" starts with the whole name "erdmobel"
    private static func startsWith(_ name: String, _ start: String) -> Bool {
        start.count >= 4 && (name + " ").hasPrefix(start + " ")
    }
}

extension ConcertReading {
    /// The events that the model read from a piece of entries, entry by entry: an event
    /// belongs to the entry with its date, and of several such entries to the one with the
    /// most similar text. With this, Streamlet keeps what it read of each entry, and reads
    /// only new entries the next time.
    public static func assign(_ events: [Entry], to entries: [String]) -> [[Entry]] {
        var result = [[Entry]](repeating: [], count: entries.count)
        guard !entries.isEmpty else { return result }
        let keys = entries.map { Normalizer.key($0) }
        for event in events {
            let mark = isoDay(in: event.date).map { "[\($0)]" }
            var candidates = entries.indices.filter { index in mark.map { entries[index].contains($0) } ?? false }
            if candidates.isEmpty { candidates = Array(entries.indices) }
            let name = Normalizer.key(event.artists + " " + event.title)
            let best = candidates.max { a, b in
                score(name, in: keys[a]) < score(name, in: keys[b])
            } ?? candidates[0]
            result[best].append(event)
        }
        return result
    }

    /// How much of a name is in a text: the share of its words
    private static func score(_ name: String, in text: String) -> Double {
        let words = name.split(separator: " ")
        guard !words.isEmpty else { return 0 }
        let textWords = Set(text.split(separator: " "))
        return Double(words.filter { textWords.contains($0) }.count) / Double(words.count)
    }
}
