import Foundation

/// A compiled regular expression with a small, convenient interface.
struct Pattern {
    private let regex: NSRegularExpression

    init(_ pattern: String, caseInsensitive: Bool = true) {
        // The patterns are constants in this module: a bad one is a programming error.
        regex = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    /// The capture groups of the first match (index 0 is the whole match), or nil.
    func firstMatch(in text: String) -> [String?]? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (0..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) }
        }
    }

    func matches(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func replacing(in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}

/// Makes names and titles from different sources comparable.
public enum Normalizer {
    /// Words that mark a version of a track, such as a remix or a live recording.
    static let versionWords: Set<String> = [
        "remix", "rmx", "mix", "edit", "version", "dub", "live", "vip", "rework", "bootleg", "flip",
        "remaster", "remastered", "instrumental", "acoustic", "demo", "reprise", "extended", "radio",
        "original", "cover", "session", "sessions", "mono", "stereo", "unplugged", "refix", "redux"
    ]

    /// Version words that do not change which song it is. "Extended Mix" and "Radio Edit"
    /// are the same song for a listener, "A-Trak Remix" is not.
    static let softVersionWords: Set<String> = [
        "original", "extended", "radio", "version", "mix", "edit", "remaster", "remastered", "album",
        "single", "mono", "stereo", "digital", "explicit", "clean", "short", "long", "full", "length", "cut"
    ]

    /// Lowercase, without diacritics and punctuation, "&" as "and", without a leading "the".
    /// "Beyoncé & The Band!" -> "beyonce and the band"
    public static func key(_ text: String) -> String {
        var s = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        s = s.replacingOccurrences(of: "&", with: " and ")
        s = s.replacingOccurrences(of: "ß", with: "ss")
        // Apostrophes join words: "can't" -> "cant"
        s = s.replacingOccurrences(of: "[’'`´]", with: "", options: .regularExpression)
        s = String(s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        var words = s.split(separator: " ").map(String.init)
        if words.count > 1, words.first == "the" { words.removeFirst() }
        return words.joined(separator: " ")
    }

    public static func tokens(_ text: String) -> [String] {
        key(text).split(separator: " ").map(String.init)
    }

    private static let artistSeparator = Pattern(#"\s*(?:,|;|/|\s&\s|\s\+\s|\sand\s|\sund\s|\sx\s|\svs\.?\s|\sfeat\.?\s|\sft\.?\s|\sfeaturing\s|\swith\s|\smit\s)\s*"#)

    /// "Kali Uchis und Helado Negro" -> ["Kali Uchis", "Helado Negro"]
    public static func splitArtists(_ text: String) -> [String] {
        let marked = artistSeparator.replacing(in: clean(text), with: "\u{1}")
        return marked.split(separator: "\u{1}")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Spaces of all kinds as plain spaces, trimmed and collapsed.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "[\\s\\u00a0\\u2009\\u202f]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func containsVersionWord(_ text: String) -> Bool {
        tokens(text).contains { versionWords.contains($0) }
    }

    private static let featuring = Pattern(#"^(?:feat\.?|ft\.?|featuring|with|w/)\s+(.+)$"#)
    private static let versionWithFeaturing = Pattern(#"^(.*?)\s*[-–—,]?\s*\b(?:feat\.?|ft\.?|featuring)\s+(.+)$"#)
    private static let trailingBracket = Pattern(#"^(.*?)\s*([(\[])([^()\[\]]*)[)\]]$"#)
    private static let trailingFeaturing = Pattern(#"^(.*?)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#)
    private static let dashPart = Pattern(#"^(.*\S)\s+[-–—‒]\s+(.+)$"#)

    public struct TitleParts: Equatable {
        public var title: String
        public var version: String?
        public var featured: [String]
    }

    /// Separates a title from its version and featured artists.
    /// "La La Tune - A-Trak Remix" -> ("La La Tune", "A-Trak Remix", [])
    /// "Get Lucky (Radio Edit - feat. Pharrell Williams)" -> ("Get Lucky", "Radio Edit", ["Pharrell Williams"])
    /// Only brackets at the end count. A round bracket without a version word stays in the
    /// title ("Song (Part 2)"), a square one goes (often a label: "Song [Warp]").
    public static func splitTitle(_ text: String) -> TitleParts {
        var title = clean(text)
        var versions: [String] = []
        var featured: [String] = []

        /// True when the part is a version or a list of featured artists.
        func takeVersion(_ part: String) -> Bool {
            var part = part.trimmingCharacters(in: .whitespaces)
            if let m = featuring.firstMatch(in: part), let names = m[1] {
                featured += splitArtists(names)
                return true
            }
            // "Radio Edit - feat. X" in one bracket
            if let m = versionWithFeaturing.firstMatch(in: part), let rest = m[1], let names = m[2],
               rest.isEmpty || containsVersionWord(rest) {
                featured += splitArtists(names)
                part = rest
                if part.isEmpty { return true }
            }
            if containsVersionWord(part) {
                versions.insert(part, at: 0)
                return true
            }
            return false
        }

        while let m = trailingBracket.firstMatch(in: title), let head = m[1], let kind = m[2], let inner = m[3] {
            guard takeVersion(inner) || kind == "[" else { break }
            title = head
        }
        // "Title - Version" (spaced dash only, so "Jazz-N-Groove" stays)
        if let m = dashPart.firstMatch(in: title), let head = m[1], let tail = m[2], takeVersion(tail) {
            title = head
        }
        if let m = trailingFeaturing.firstMatch(in: title), let head = m[1], let names = m[2] {
            featured += splitArtists(names)
            title = head
        }
        let version = versions.joined(separator: " ")
        return TitleParts(title: clean(title), version: version.isEmpty ? nil : version, featured: featured)
    }

    /// The words of a version that change which song it is.
    /// "Extended Mix" -> [], "A-Trak Remix Extended Version" -> ["a", "trak", "remix"]
    public static func versionSignature(_ version: String?) -> Set<String> {
        guard let version else { return [] }
        return Set(tokens(version).filter { !softVersionWords.contains($0) && Int($0) == nil })
    }

    /// 1 for equal strings, 0 for completely different ones (Levenshtein distance).
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var previous = Array(0...y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
    }

    /// True when `needle` occurs in `haystack` as whole words. Both are keys.
    /// Like `tokenMatch` in bytespotting: "foo" occurs in "the foo band".
    public static func containsWords(_ haystack: String, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return false }
        return " \(haystack) ".contains(" \(needle) ")
    }
}
