import Foundation

/// The parts of reading a concert listing with a language model that need no model:
/// checking the dates and kinds it gives, and making concerts of them.
public enum ConcertReading {
    /// What the model reads from one entry of a listing
    public struct Entry: Codable, Hashable {
        /// "yyyy-MM-dd", as the model gives it
        public var date: String
        /// The performers, separated by commas
        public var artists: String
        /// The name of the event when it is not the name of the performers, or empty
        public var title: String
        /// The venue when the page names one per entry, or empty
        public var venue: String
        /// concert, club, other
        public var kind: String

        public init(date: String, artists: String, title: String = "", venue: String = "", kind: String = "concert") {
            self.date = date
            self.artists = artists
            self.title = title
            self.venue = venue
            self.kind = kind
        }
    }

    /// The concerts of the entries, in date order. Entries without a valid date, without
    /// performers, of another kind, or in the past are left out.
    /// - Parameters:
    ///   - source: a short id of the page, for the ids of the concerts
    ///   - city: the city of the page
    ///   - venue: the venue for entries that name none, for example the site name
    ///   - keepsVenue: the venue for all entries: a page of one venue names its rooms.
    ///   - today: "yyyy-MM-dd"
    public static func concerts(from entries: [Entry], source: String, city: String, venue: String,
                                today: String, link: URL? = nil, keepsVenue: Bool = false) -> [Concert] {
        var seen = Set<String>()
        var result: [Concert] = []
        let labels = labels(in: entries)
        for entry in entries {
            guard entry.kind.lowercased() == "concert", let iso = isoDay(in: entry.date),
                  let day = validDay(iso, today: today) else { continue }
            let artists = entry.artists.split(separator: ",").map { readable(clean(String($0))) }
                .filter { !$0.isEmpty }.joined(separator: ", ")
            let title = labels.contains(Normalizer.key(entry.title)) || !isEventName(entry.title, artists: artists)
                ? "" : clean(entry.title)
            guard !artists.isEmpty, artists.count <= 300, title.count <= 300 else { continue }
            // "Title (mit A, B)" keeps the performers in the name, as Byte FM does.
            let name = title.isEmpty || Normalizer.key(title) == Normalizer.key(artists) ? artists : "\(title) (mit \(artists))"
            let place = keepsVenue || clean(entry.venue).isEmpty ? venue : clean(entry.venue)
            let id = "\(source)-\(day)-\(Normalizer.key(name).prefix(60))"
            guard seen.insert(id).inserted else { continue }
            result.append(Concert(id: id, name: name, day: day, city: city, venue: place, link: link))
        }
        return result.sorted { $0.day < $1.day }
    }

    /// True when the entries are the programme of one venue: they name a few places again
    /// and again, its rooms. A page of many venues names many places, each a few times.
    public static func isOneVenue(_ entries: [Entry]) -> Bool {
        let places = entries.map { Normalizer.key(clean($0.venue)) }.filter { !$0.isEmpty }
        guard places.count >= 5 else { return true }
        let counts = Dictionary(places.map { ($0, 1) }, uniquingKeysWith: +).values.sorted(by: >)
        return Double(counts.prefix(3).reduce(0, +)) >= Double(places.count) * 0.8
    }

    /// A title is the name of an event, a festival or a series, for example, and not one of
    /// the other texts that the model takes for it: the performers again, with a status
    /// ("NAME – sold out"), a tour, the presenters, a genre list, or the day of the week.
    static func isEventName(_ title: String, artists: String) -> Bool {
        let key = Normalizer.key(title)
        guard key.replacingOccurrences(of: " ", with: "").count > 3 else { return false }
        for artist in artists.split(separator: ",") {
            let artistKey = Normalizer.key(String(artist))
            if artistKey.count >= 3, " \(key) ".contains(" \(artistKey) ") { return false }
        }
        if title.contains("|") { return false }
        return title.range(of: #"\w*tour\b|präsentier|presents?\b|presented|support|special guests?"#,
                           options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// Titles that many entries with other performers share are labels of the page, such as
    /// "concert", "sold out" or the name of a room, not names of events.
    static func labels(in entries: [Entry]) -> Set<String> {
        var performers: [String: Set<String>] = [:]
        for entry in entries {
            let key = Normalizer.key(entry.title)
            guard !key.isEmpty else { continue }
            performers[key, default: []].insert(Normalizer.key(entry.artists))
        }
        return Set(performers.filter { $0.value.count >= 3 }.keys)
    }

    /// The yyyy-MM-dd in a text: a model can copy more of the line than the date.
    static func isoDay(in text: String) -> String? {
        text.firstMatch(of: #/\d{4}-\d{2}-\d{2}/#).map { String($0.0) }
    }

    /// A day between today and in 18 months. A date in the past one year later: pages
    /// often leave out the year, and the model then takes the current year.
    static func validDay(_ text: String, today: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.count == 10, let date = Concert.date(of: text), let now = Concert.date(of: today) else { return nil }
        let calendar = Calendar.current
        var day = Concert.dayString(date)
        guard day == text else { return nil }
        if day < today, let next = calendar.date(byAdding: .year, value: 1, to: date),
           calendar.dateComponents([.month], from: now, to: next).month ?? 99 < 12,
           calendar.dateComponents([.day], from: date, to: now).day ?? 0 > 7 {
            day = Concert.dayString(next)
        }
        guard day >= today, let limit = calendar.date(byAdding: .month, value: 18, to: now),
              day <= Concert.dayString(limit) else { return nil }
        return day
    }

    private static func clean(_ text: String) -> String {
        let quotes = CharacterSet(charactersIn: "\"“”„‘’«»")
        return Normalizer.clean(text).trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Dates

extension ConcertReading {
    private static let monthNames: [String: Int] = [
        "jan": 1, "january": 1, "januar": 1, "jän": 1, "jaen": 1, "janv": 1, "janvier": 1,
        "feb": 2, "february": 2, "februar": 2, "febr": 2, "fev": 2, "février": 2,
        "mar": 3, "march": 3, "mär": 3, "märz": 3, "maerz": 3, "mrz": 3, "mars": 3,
        "apr": 4, "april": 4, "avr": 4, "avril": 4,
        "may": 5, "mai": 5,
        "jun": 6, "june": 6, "juni": 6, "juin": 6,
        "jul": 7, "july": 7, "juli": 7, "juil": 7, "juillet": 7,
        "aug": 8, "august": 8, "aout": 8, "août": 8,
        "sep": 9, "sept": 9, "september": 9, "septembre": 9,
        "oct": 10, "october": 10, "okt": 10, "oktober": 10, "octobre": 10,
        "nov": 11, "november": 11, "novembre": 11,
        "dec": 12, "december": 12, "dez": 12, "dezember": 12, "déc": 12, "décembre": 12,
    ]

    private static let monthPattern = monthNames.keys.sorted { $0.count > $1.count }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")

    /// The forms of dates on listing pages. The year is optional in all of them.
    private static let datePatterns: [(regex: NSRegularExpression, order: (day: Int, month: Int, year: Int))] = [
        // 2026-12-05
        (#"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)"#, (3, 2, 1)),
        // 05.12.2026, 5.12.26, 05.12.
        (#"(?<![\d.])(\d{1,2})\.(\d{1,2})\.(\d{4}|\d{2}(?![\d:.]))?"#, (1, 2, 3)),
        // 05 DEC 26, 5. Dezember 2026, 5 Feb
        (#"(?<![\d.])(\d{1,2})(?:st|nd|rd|th)?\.?\s*(\#(monthPattern))\b\.?,?(?:\s+(\d{4}|'?\d{2})(?![\d:.]))?"#, (1, 2, 3)),
        // December 5, 2026; Dec 5
        (#"\b(\#(monthPattern))\b\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?![\d:.])(?:,?\s+(\d{4}))?"#, (2, 1, 3)),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }

    /// Writes after each date of the text its exact form, "05 DEC 26" -> "05 DEC 26 [2026-12-05]".
    /// A date without a year is the next such day from a week ago on.
    public static func annotatingDates(in text: String, today: String) -> String {
        guard let now = Concert.date(of: today) else { return text }
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: now)
        let ns = text as NSString
        var marks: [(end: Int, day: String)] = []
        var taken: [NSRange] = []
        for (regex, order) in datePatterns {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
                func group(_ i: Int) -> String? {
                    let range = match.range(at: i)
                    return range.location == NSNotFound ? nil : ns.substring(with: range)
                }
                guard let dayText = group(order.day), let day = Int(dayText), let monthText = group(order.month) else { continue }
                guard let month = Int(monthText) ?? monthNames[monthText.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))],
                      (1...12).contains(month), (1...31).contains(day) else { continue }
                var year: Int?
                if let yearText = group(order.year)?.trimmingCharacters(in: CharacterSet(charactersIn: "'")), let value = Int(yearText) {
                    year = value < 100 ? 2000 + value : value
                    // Two digits that are no year near today: a time, a number
                    if let y = year, abs(y - currentYear) > 2 { year = nil }
                }
                if year == nil {
                    year = currentYear
                    if let date = calendar.date(from: DateComponents(year: currentYear, month: month, day: day)),
                       calendar.dateComponents([.day], from: date, to: now).day ?? 0 > 7 {
                        year = currentYear + 1
                    }
                }
                guard let year, let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                      calendar.component(.day, from: date) == day else { continue }
                taken.append(match.range)
                marks.append((match.range.location + match.range.length, Concert.dayString(date)))
            }
        }
        var result = text
        for mark in marks.sorted(by: { $0.end > $1.end }) {
            let index = String.Index(utf16Offset: mark.end, in: result)
            result.insert(contentsOf: " [\(mark.day)]", at: index)
        }
        return result
    }
}

// MARK: - Names

extension ConcertReading {
    /// The names as the page writes them. A model can change a name a little while it reads
    /// ("MUIREANN" -> "Muiraine"): a name that is not in the text becomes the most similar
    /// line of the text, when one is similar enough.
    public static func aligningNames(_ entries: [Entry], with text: String) -> [Entry] {
        let textKey = " " + Normalizer.key(text) + " "
        // The lines, and their parts: a line can hold a name and more, as "NAME | Tour 2027".
        var lines = Set<String>()
        for line in text.split(separator: "\n") {
            let parts: [Substring] = line.split(separator: #/\s+(?:\||\+|//|–|-)\s+|:\s+/#)
            for part in [line] + parts {
                let clean = Normalizer.clean(String(part))
                if clean.count >= 2, clean.count <= 120 { lines.insert(clean) }
            }
        }
        func aligned(_ name: String) -> String {
            let key = Normalizer.key(name)
            guard !key.isEmpty, !textKey.contains(" \(key) ") else { return name }
            var best: (line: String, score: Double)?
            for line in lines {
                let score = Normalizer.similarity(key, Normalizer.key(line))
                if score > best?.score ?? 0 { best = (line, score) }
            }
            guard let best, best.score >= 0.75 else { return name }
            return readable(best.line)
        }
        return entries.map { entry in
            var entry = entry
            entry.artists = entry.artists.split(separator: ",")
                .map { aligned($0.trimmingCharacters(in: .whitespaces)) }
                .joined(separator: ", ")
            return entry
        }
    }

    /// "MUIREANN BRADLEY" -> "Muireann Bradley"; other casing stays.
    static func readable(_ name: String) -> String {
        let letters = name.filter(\.isLetter)
        // Short names in capitals are often written so: "MGMT", "SAULT"
        guard letters.count > 5, letters == letters.uppercased() else { return name }
        return name.capitalized
    }
}

// MARK: - Text for the model

extension ConcertReading {
    private static let dateMark = try! NSRegularExpression(pattern: #"\[\d{4}-\d{2}-\d{2}\]"#)

    static func hasDateMark(_ line: Substring) -> Bool {
        let text = String(line)
        return dateMark.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// The line between two entries of a listing, after `markingEntries`
    public static let entrySeparator = "---"
    /// The start of a line that marks an element in a group of like elements, with its depth
    /// in the page: "\u{1E}12". The page reader writes these lines.
    public static let groupMark: Character = "\u{1E}"

    /// Finds the entries of a listing: of the groups of like elements in the page, the one in
    /// which almost each element has one date. Its marks become `entrySeparator` lines, and
    /// the other marks go. Without such a group the text has no separators.
    public static func markingEntries(in text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        func depth(_ line: Substring) -> Int? {
            line.first == groupMark ? Int(line.dropFirst()) : nil
        }
        var best: (depth: Int, score: Int)?
        for candidate in Set(lines.compactMap(depth)).sorted() {
            var days: [Set<String>] = []
            var current: Set<String>?
            for line in lines {
                if depth(line) == candidate {
                    if let current { days.append(current) }
                    current = []
                } else if current != nil {
                    current!.formUnion(markedDays(in: line))
                }
            }
            if let current { days.append(current) }
            let single = days.filter { $0.count == 1 }.count
            let dated = days.filter { !$0.isEmpty }.count
            guard single >= 3, Double(single) >= 0.7 * Double(dated) else { continue }
            if single > best?.score ?? 0 { best = (candidate, single) }
        }
        return lines.compactMap { line -> String? in
            guard let level = depth(line) else { return line.first == groupMark ? nil : String(line) }
            return level == best?.depth ? entrySeparator : nil
        }.joined(separator: "\n")
    }

    private static func markedDays(in line: Substring) -> Set<String> {
        let text = String(line)
        let range = NSRange(location: 0, length: (text as NSString).length)
        return Set(dateMark.matches(in: text, range: range).map { (text as NSString).substring(with: $0.range) })
    }

    /// The lines of a text with marked dates (see `annotatingDates`) that can belong to an
    /// event: the lines near a date. Long lines without a date are descriptions and go.
    /// A text with entries (see `markingEntries`) keeps its separators, around the entries
    /// that have a date.
    public static func eventLines(of text: String, before: Int = 3, after: Int = 4, maxLength: Int = 160) -> [String] {
        let all = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard all.contains(where: { $0 == entrySeparator }) else {
            return nearDates(Array(all), before: before, after: after, maxLength: maxLength)
        }
        var result: [String] = []
        for entry in all.split(separator: Substring(entrySeparator)) {
            let lines = nearDates(Array(entry), before: 6, after: 6, maxLength: maxLength)
            guard !lines.isEmpty else { continue }
            if !result.isEmpty { result.append(entrySeparator) }
            result += lines
        }
        return result
    }

    private static func nearDates(_ lines: [Substring], before: Int, after: Int, maxLength: Int) -> [String] {
        let dated = lines.indices.filter { hasDateMark(lines[$0]) }
        var keep = Set<Int>()
        for index in dated {
            for i in max(0, index - before)...min(lines.count - 1, index + after) { keep.insert(i) }
        }
        return keep.sorted().compactMap { i in
            let line = lines[i]
            if line.count <= maxLength { return String(line) }
            return hasDateMark(line) ? String(line.prefix(maxLength * 2)) : nil
        }
    }

    /// Pieces of at most `limit` characters. Each piece has a date. Neighbouring pieces share
    /// `overlap` lines, so that an event at the end of a piece is whole in the next one.
    /// Lines with entries (see `markingEntries`) break only between entries and need no overlap.
    public static func pieces(of lines: [String], limit: Int, overlap: Int = 3) -> [String] {
        if lines.contains(entrySeparator) {
            var pieces: [String] = []
            var piece: [String] = []
            var length = 0
            for entry in lines.split(separator: entrySeparator) {
                let size = entry.reduce(0) { $0 + $1.count + 1 } + entrySeparator.count + 1
                if !piece.isEmpty, length + size > limit {
                    pieces.append(piece.joined(separator: "\n"))
                    piece = []
                    length = 0
                }
                if !piece.isEmpty { piece.append(entrySeparator) }
                piece += entry
                length += size
            }
            if !piece.isEmpty { pieces.append(piece.joined(separator: "\n")) }
            return pieces.filter { $0.split(separator: "\n").contains(where: hasDateMark) }
        }
        var pieces: [String] = []
        var start = 0
        while start < lines.count {
            var end = start
            var length = 0
            while end < lines.count, length + lines[end].count + 1 <= limit || end == start {
                length += lines[end].count + 1
                end += 1
            }
            let piece = lines[start..<end]
            if piece.contains(where: { hasDateMark(Substring($0)) }) { pieces.append(piece.joined(separator: "\n")) }
            if end >= lines.count { break }
            start = max(start + 1, end - overlap)
        }
        return pieces
    }
}
