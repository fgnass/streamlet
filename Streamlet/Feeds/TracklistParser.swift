import Foundation

/// Reads track lists from text, for example the description of a DJ set:
///
///     00:00 Artist - Track
///     1:03:42 Artist - Track (Someone Remix) [Label]
///     1. Artist – Track
///     Artist - Track w/ Other Artist - Other Track
///
/// The order of artist and title differs between authors. Songs that the page names
/// with a clear artist and title (`known`) decide the order. Without them, each line
/// gets both readings.
public enum TracklistParser {
    public struct Line: Equatable {
        public var offset: TimeInterval?
        public var left: String
        public var right: String
    }

    public enum Order: Equatable {
        case artistFirst, titleFirst
    }

    private static let timestampFirst = Pattern(#"^[\[(]?((?:\d{1,2}:)?\d{1,2}:\d{2})[\])]?(?:\s*[-–—|:.)]\s*|\s+)(.+)$"#)
    private static let timestampLast = Pattern(#"^(.+?)\s*[-–—|]?\s*[\[(]?((?:\d{1,2}:)?\d{1,2}:\d{2})[\])]?$"#)
    private static let number = Pattern(#"^#?(\d{1,3})\s*[.)]\s+(.+)$"#)
    private static let dash = Pattern(#"^(.+?)\s+[-–—‒~]\s+(.+)$"#)
    private static let together = Pattern(#"\s+w/\s+"#)
    private static let url = Pattern(#"https?://|www\."#)
    /// Placeholders for tracks that the DJ does not name
    private static let unknownNames: Set<String> = ["id", "unknown", "tba", "tbc", "untitled", ""]

    /// The track lines of a text. Lines with a time stamp win. Without them, numbered
    /// lines count. Other text (links, greetings) is ignored.
    public static func lines(in text: String) -> [Line] {
        var stamped: [Line] = [], numbered: [Line] = []
        for raw in text.components(separatedBy: .newlines) {
            guard let marked = markedLine(raw) else { continue }
            let (offset, isNumbered, body) = (marked.offset, marked.isNumbered, marked.body)
            guard offset != nil || isNumbered else { continue }
            let parsed = parts(of: body).map { Line(offset: offset, left: $0.0, right: $0.1) }
            if offset != nil { stamped += parsed } else { numbered += parsed }
        }
        return stamped.count >= 2 ? stamped : (numbered.count >= 2 ? numbered : stamped + numbered)
    }

    /// A line without its number ("1.") and time stamp ("1:03:42"), or nil for an empty
    /// line or a link.
    static func markedLine(_ raw: String) -> (offset: TimeInterval?, isNumbered: Bool, body: String)? {
        var body = Normalizer.clean(raw)
        guard !body.isEmpty, !url.matches(body) else { return nil }
        var isNumbered = false
        if let m = number.firstMatch(in: body), let rest = m[2] {
            body = rest
            isNumbered = true
        }
        var offset: TimeInterval?
        if let m = timestampFirst.firstMatch(in: body), let time = m[1], let rest = m[2] {
            offset = seconds(time)
            body = rest
        } else if let m = timestampLast.firstMatch(in: body), let rest = m[1], let time = m[2] {
            offset = seconds(time)
            body = rest
        }
        return (offset, isNumbered, body)
    }

    /// Splits one line into its tracks: "A - B w/ C - D" is two tracks played together.
    static func parts(of body: String) -> [(String, String)] {
        together.replacing(in: body, with: "\u{1}").split(separator: "\u{1}").compactMap { piece in
            guard let m = dash.firstMatch(in: String(piece)), let left = m[1], let right = m[2] else { return nil }
            let l = left.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
            if unknownNames.contains(Normalizer.key(l)) || unknownNames.contains(Normalizer.key(Normalizer.splitTitle(r).title)) {
                return nil
            }
            return (l, r)
        }
    }

    /// "1:03:42" -> 3822
    static func seconds(_ stamp: String) -> TimeInterval? {
        let parts = stamp.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return TimeInterval(parts.reduce(0) { $0 * 60 + $1 })
    }

    /// Finds out whether the lines put the artist or the title first. Songs with a known
    /// artist and title decide. A version in brackets ("(Extended Mix)") also tells
    /// which side is the title. Nil when nothing decides.
    public static func order(of lines: [Line], known: [(artist: String, title: String)] = []) -> Order? {
        var artistFirst = 0, titleFirst = 0
        for line in lines {
            for song in known {
                if Matcher.titlesMatch(song.title, line.right) && Matcher.artistsMatch([song.artist], Normalizer.splitArtists(line.left)) {
                    artistFirst += 2
                } else if Matcher.titlesMatch(song.title, line.left) && Matcher.artistsMatch([song.artist], Normalizer.splitArtists(line.right)) {
                    titleFirst += 2
                }
            }
            let leftVersion = Normalizer.splitTitle(line.left).version != nil
            let rightVersion = Normalizer.splitTitle(line.right).version != nil
            if rightVersion && !leftVersion { artistFirst += 1 }
            if leftVersion && !rightVersion { titleFirst += 1 }
        }
        if artistFirst > titleFirst { return .artistFirst }
        if titleFirst > artistFirst { return .titleFirst }
        return nil
    }

    /// The readings of a line. Without a known order, artist first comes first:
    /// most track lists use it.
    public static func readings(of line: Line, order: Order?) -> [TrackRef] {
        let artistFirst = track(artist: line.left, title: line.right)
        let titleFirst = track(artist: line.right, title: line.left)
        switch order {
        case .artistFirst: return [artistFirst]
        case .titleFirst: return [titleFirst]
        case nil: return [artistFirst, titleFirst]
        }
    }

    static func track(artist: String, title: String) -> TrackRef {
        let parts = Normalizer.splitTitle(title)
        return TrackRef(artists: Normalizer.splitArtists(artist) + parts.featured, title: parts.title, version: parts.version)
    }

    /// The candidates of a text, in the order of the lines.
    public static func candidates(in text: String, known: [(artist: String, title: String)] = []) -> [Candidate] {
        candidates(for: lines(in: text), known: known)
    }

    public static func candidates(for lines: [Line], known: [(artist: String, title: String)] = []) -> [Candidate] {
        let order = order(of: lines, known: known)
        return lines.map { Candidate(item: .track(readings(of: $0, order: order)), offset: $0.offset) }
    }
}
