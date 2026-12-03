import Foundation

/// A player or link of a service in a page. Its tracks come from the service.
public enum Embed: Hashable {
    case youtube(videoID: String)
    /// kind is "track", "album" or "playlist"
    case spotify(kind: String, id: String)
    case deezer(kind: String, id: String)
    /// The player that bandcamp.com gives to other sites
    case bandcampPlayer(URL)
    /// A track or album page on <artist>.bandcamp.com
    case bandcampPage(URL)

    public init?(url: URL) {
        guard url.scheme == "https" || url.scheme == "http", let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        func isHost(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

        if host != "music.youtube.com", let id = PageRoute.youTubeVideoID(url) {
            self = .youtube(videoID: id)
        } else if isHost("youtube-nocookie.com"), parts.count >= 2, parts[0] == "embed", PageRoute.youTubeVideoID(
            URL(string: "https://www.youtube.com/embed/\(parts[1])")!) != nil {
            self = .youtube(videoID: parts[1])
        } else if host == "open.spotify.com" {
            let rest = parts.filter { !$0.hasPrefix("intl-") && $0 != "embed" }
            guard rest.count >= 2, ["track", "album", "playlist"].contains(rest[0]),
                  rest[1].count == 22, rest[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            self = .spotify(kind: rest[0], id: rest[1])
        } else if host == "widget.deezer.com" || host == "deezer.com" || host == "www.deezer.com" {
            // deezer.com/de/track/ID, widget.deezer.com/widget/dark/track/ID
            guard let index = parts.firstIndex(where: { ["track", "album", "playlist"].contains($0) }),
                  index + 1 < parts.count, parts[index + 1].count <= 20,
                  !parts[index + 1].isEmpty, parts[index + 1].allSatisfy(\.isNumber) else { return nil }
            self = .deezer(kind: parts[index], id: parts[index + 1])
        } else if host == "bandcamp.com", parts.first == "EmbeddedPlayer" {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            components.scheme = "https"
            components.fragment = nil
            guard let player = components.url else { return nil }
            self = .bandcampPlayer(player)
        } else if isHost("bandcamp.com"), host != "bandcamp.com", parts.count >= 2, ["track", "album"].contains(parts[0]) {
            guard let page = URL(string: "https://\(host)/\(parts[0])/\(parts[1])") else { return nil }
            self = .bandcampPage(page)
        } else {
            return nil
        }
    }
}

/// What a page gives: tracks read from the page, or a player whose tracks the service tells.
public enum GenericItem: Equatable {
    case candidates([Candidate])
    case embed(Embed, title: String?)
}

/// Reads tracks from any page.
public enum GenericReader {
    /// Structured data (schema.org) names the music of a page clearly: when it has any,
    /// only it counts. Otherwise the players, links and track lists count, in page order.
    public static func items(from page: GenericPage) -> [GenericItem] {
        let structured = structuredCandidates(page.structured)
        if !structured.isEmpty { return [.candidates(structured)] }

        // First each line on its own, then the lists: a quoted title counts only when the
        // page has a few of them.
        enum Token {
            case line(TracklistParser.Line, isMarked: Bool)
            case quoted(TrackRef, fallback: (line: TracklistParser.Line, isMarked: Bool)?)
            case other
            case embed(Embed, title: String?)
            case card(Candidate)
        }
        // The page as one stream: lines, players and cards in reading order.
        enum Piece { case line(String), link(Embed, String?), card(Candidate) }
        var pieces: [Piece] = []
        var embeds = Set<Embed>()
        for part in page.parts.prefix(5000) {
            if let card = card(part) { pieces.append(.card(card)) }
            for raw in part.lines ?? [] {
                let line = Normalizer.clean(footnote.replacing(in: raw, with: ""))
                if !line.isEmpty { pieces.append(.line(line)) }
            }
            if let link = part.link, let url = URL(string: link), let embed = Embed(url: url),
               embeds.insert(embed).inserted, embeds.count <= 100 {
                pieces.append(.link(embed, part.title.map(Normalizer.clean)))
            }
        }
        var tokens: [Token] = []
        var index = 0
        while index < pieces.count {
            defer { index += 1 }
            let line: String
            switch pieces[index] {
            case .line(let text): line = text
            case .link(let embed, let title):
                tokens.append(.embed(embed, title: title))
                continue
            case .card(let candidate):
                tokens.append(.card(candidate))
                continue
            }
            if let track = quotedTrack(line) {
                tokens.append(.quoted(track, fallback: trackLine(line)))
            } else if let title = quotedTitle(line), index + 1 < pieces.count,
                      case .line(let next) = pieces[index + 1], let artist = artistLine(next) {
                // "“Title”" and the artist in the next line, like a card of a list
                tokens.append(.quoted(TracklistParser.track(artist: artist, title: title), fallback: nil))
                index += 1
            } else if let track = trackLine(line) {
                tokens.append(.line(track.line, isMarked: track.isMarked))
            } else {
                tokens.append(.other)
            }
        }
        let quotedCount = tokens.filter { if case .quoted = $0 { return true } else { return false } }.count
        let useQuoted = quotedCount >= 3

        // Lines that stand alone, between other text, count when the page has a few:
        // cards of a list ("Artist – Title", a date, a teaser).
        enum Built { case item(GenericItem), lone([TracklistParser.Line], positions: [Int]) }
        var built: [Built] = []
        var run: [TracklistParser.Line] = []
        var runStart = 0
        var runIsMarked = false
        func flush() {
            // Three lines in a row make a list. Numbers or time stamps make two enough.
            if run.count >= 3 || (runIsMarked && run.count >= 2) {
                built.append(.item(.candidates(TracklistParser.candidates(for: run))))
            } else if !run.isEmpty {
                built.append(.lone(run, positions: Array(runStart..<runStart + run.count)))
            }
            run = []
            runIsMarked = false
        }
        for (position, token) in tokens.enumerated() {
            if run.isEmpty { runStart = position }
            switch token {
            case .quoted(let track, _) where useQuoted:
                flush()
                built.append(.item(.candidates([Candidate(item: .track([track]))])))
            case .quoted(_, let fallback?):
                run.append(fallback.line)
                runIsMarked = runIsMarked || fallback.isMarked
            case .line(let line, let isMarked):
                run.append(line)
                runIsMarked = runIsMarked || isMarked
            case .quoted, .other:
                flush()
            case .embed(let embed, let title):
                flush()
                built.append(.item(.embed(embed, title: title)))
            case .card(let candidate):
                flush()
                built.append(.item(.candidates([candidate])))
            }
        }
        flush()
        let lone = built.flatMap { piece -> [TracklistParser.Line] in if case .lone(let lines, _) = piece { return lines } else { return [] } }
        let positions = built.flatMap { piece -> [Int] in if case .lone(_, let p) = piece { return p } else { return [] } }
        let useLone = lone.count >= 4 && isRegular(positions)
        // All the cards of a page put the artist on the same side.
        let loneOrder = TracklistParser.order(of: lone)
        return built.compactMap { piece -> GenericItem? in
            switch piece {
            case .item(let item): return item
            case .lone(let lines, _):
                guard useLone else { return nil }
                return .candidates(lines.map { Candidate(item: .track(TracklistParser.readings(of: $0, order: loneOrder)), offset: $0.offset) })
            }
        }
    }

    /// A card with an artist and a title in elements of their own
    static func card(_ part: GenericPage.Part) -> Candidate? {
        guard let rawArtist = part.artist, let rawTitle = part.title else { return nil }
        let artist = Normalizer.clean(rawArtist), title = Normalizer.clean(rawTitle)
        guard !artist.isEmpty, !title.isEmpty, artist.count <= 150, title.count <= 150 else { return nil }
        if part.kind == "album" {
            let artists = Normalizer.splitArtists(artist)
            guard !artists.isEmpty else { return nil }
            return Candidate(item: .album(AlbumRef(artists: artists, title: title)))
        }
        return Candidate(item: .track([TracklistParser.track(artist: artist, title: title)]))
    }

    private static let year = Pattern(#"\s*\((?:19|20)\d{2}\)$"#)
    /// Footnote marks like "[310]" (Wikipedia)
    private static let footnote = Pattern(#"\[\d{1,4}\]"#)
    /// "“Title”" alone in a line
    private static let wholeQuote = Pattern(#"^[“"‘„«](.+?)[”"’“»]$"#)
    /// "Artist: “Title”", "Artist – “Title”", "Artist, “Title” (Remix)"
    private static let artistAndQuote = Pattern(#"^([^“"‘„«:]{1,80}?)\s*(?::|,|\s[-–—])\s*[“"‘„«](.+?)[”"’“»]\s*([(\[][^()\[\]]*[)\]])?$"#)
    /// "21 May 1997", "May 1997", "10/10", "100/100"
    private static let dateOrScore = Pattern(#"\b\d{1,2}\.? (?:jan|feb|mar|mär|apr|may|mai|jun|jul|aug|sep|oct|okt|nov|dec|dez)[a-z]*\.? \d{4}\b|\b(?:jan|feb|mar|mär|apr|may|mai|jun|jul|aug|sep|oct|okt|nov|dec|dez)[a-z]* \d{1,2},? \d{4}\b|^\d+(?:\.\d+)?\s*/\s*\d+$"#)

    static func quotedTitle(_ line: String) -> String? {
        guard line.count <= 120, let m = wholeQuote.firstMatch(in: line), let title = m[1] else { return nil }
        return title
    }

    /// The short line after a quoted title, when it can be an artist.
    static func artistLine(_ line: String) -> String? {
        guard line.count <= 60, line.split(separator: " ").count <= 8, quotedTitle(line) == nil,
              !["by", "von"].contains(Normalizer.key(line)), !dateOrScore.matches(line),
              line.contains(where: \.isLetter) else { return nil }
        return line
    }

    static func quotedTrack(_ line: String) -> TrackRef? {
        guard line.count <= 150, let m = artistAndQuote.firstMatch(in: line), let artist = m[1], let title = m[2],
              artist.split(separator: " ").count <= 8, !sentenceEnd.matches(artist) else { return nil }
        return TracklistParser.track(artist: artist, title: title + (m[3].map { " " + $0 } ?? ""))
    }

    private static let sentenceEnd = Pattern(#"\p{Ll}{2,}[.:]$"#)

    /// Cards of a list repeat: their lines come at nearly the same distance from each other.
    static func isRegular(_ positions: [Int]) -> Bool {
        let gaps = zip(positions.dropFirst(), positions).map { $0 - $1 }.sorted()
        guard !gaps.isEmpty else { return false }
        let median = gaps[gaps.count / 2]
        let close = gaps.filter { abs($0 - median) <= 1 }.count
        return Double(close) >= 0.7 * Double(gaps.count)
    }

    /// Pages often show a song twice, for example as a video and as a Spotify player.
    /// The first one stays and gets the links of the others.
    public static func merge(_ candidates: [Candidate]) -> [Candidate] {
        var result: [Candidate] = []
        var index: [String: Int] = [:]
        for candidate in candidates {
            let key: String
            switch candidate.item {
            case .track(let readings):
                guard let first = readings.first else { continue }
                key = "t " + Normalizer.key(first.artists.joined(separator: " ")) + " | " + Normalizer.key(first.title)
                    + " | " + Normalizer.key(first.version ?? "")
            case .album(let album):
                key = "a " + Normalizer.key(album.artists.joined(separator: " ")) + " | " + Normalizer.key(album.title)
            }
            if let existing = index[key] {
                for link in candidate.knownLinks where !result[existing].knownLinks.contains(where: { $0.service == link.service }) {
                    result[existing].knownLinks.append(link)
                }
            } else {
                index[key] = result.count
                result.append(candidate)
            }
        }
        return result
    }

    /// A line that looks like "Artist – Title", maybe numbered or with a time stamp.
    /// Long lines are text, not a list.
    static func trackLine(_ raw: String) -> (line: TracklistParser.Line, isMarked: Bool)? {
        guard let marked = TracklistParser.markedLine(raw), marked.body.count <= 150 else { return nil }
        let parts = TracklistParser.parts(of: marked.body)
        guard parts.count == 1, var (left, right) = parts.first else { return nil }
        // "Records Revisited: Artist – Title (2006)": a heading before the artist, a year after the title
        if let colon = left.range(of: ": ", options: .backwards) { left = String(left[colon.upperBound...]) }
        right = year.replacing(in: right, with: "")
        guard !left.isEmpty, !right.isEmpty else { return nil }
        for side in [left, right] {
            guard side.count <= 80, side.split(separator: " ").count <= 12, !dateOrScore.matches(side) else { return nil }
        }
        // A sentence: "The album – his fourth – came out in May." Names can end with an
        // abbreviation ("Fontaines D.C."), sentences end with a word.
        if sentenceEnd.matches(marked.body) { return nil }
        return (TracklistParser.Line(offset: marked.offset, left: left, right: right),
                marked.offset != nil || marked.isNumbered)
    }

    // MARK: Structured data

    /// The tracks and albums in JSON-LD (schema.org MusicRecording, MusicAlbum, MusicPlaylist).
    public static func structuredCandidates(_ texts: [String]) -> [Candidate] {
        var candidates: [Candidate] = []
        var seen = Set<QueueItem>()
        var steps = 0

        func add(_ item: QueueItem) {
            if seen.insert(item).inserted { candidates.append(Candidate(item: item)) }
        }

        func visit(_ node: Any, depth: Int) {
            steps += 1
            guard depth < 30, steps < 100_000 else { return }
            if let array = node as? [Any] {
                array.forEach { visit($0, depth: depth + 1) }
                return
            }
            guard let object = node as? [String: Any] else { return }
            let types = Set((object["@type"] as? String).map { [$0] } ?? object["@type"] as? [String] ?? [])
            if types.contains("MusicAlbum"), let name = text(object["name"]) {
                let artists = names(object["byArtist"])
                if !artists.isEmpty { add(.album(AlbumRef(artists: artists, title: name))) }
                return
            }
            if types.contains("MusicRecording"), let name = text(object["name"]) {
                var artists = names(object["byArtist"])
                if artists.isEmpty, let album = object["inAlbum"] as? [String: Any] { artists = names(album["byArtist"]) }
                if !artists.isEmpty { add(.track([TracklistParser.track(artist: artists.joined(separator: ", "), title: name)])) }
                return
            }
            // The order of keys in a JSON object is lost: sorted keys keep the result stable.
            for key in object.keys.sorted() where key != "@context" {
                if let value = object[key] { visit(value, depth: depth + 1) }
            }
        }

        for text in texts.prefix(20) {
            guard text.utf8.count <= 1_000_000, let data = text.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(root, depth: 0)
        }
        return candidates
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let cleaned = Normalizer.clean(decodeEntities(string))
        return cleaned.isEmpty ? nil : cleaned
    }

    /// byArtist can be a name, an object with a name or a list of them.
    private static func names(_ value: Any?) -> [String] {
        if let string = text(value) { return Normalizer.splitArtists(string) }
        if let object = value as? [String: Any] { return text(object["name"]).map { [$0] } ?? [] }
        if let array = value as? [Any] { return array.flatMap { names($0) } }
        return []
    }

    // MARK: HTML

    /// Replaces the HTML entities in a text: "&amp;" -> "&", "&#8217;" -> "’".
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " "]
        var result = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            let after = rest[rest.index(after: start)...]
            if let end = after.prefix(10).firstIndex(of: ";") {
                let name = after[..<end]
                var replacement: String?
                if let value = named[String(name)] {
                    replacement = value
                } else if name.hasPrefix("#x") || name.hasPrefix("#X"), let code = UInt32(name.dropFirst(2), radix: 16) {
                    replacement = Unicode.Scalar(code).map { String(Character($0)) }
                } else if name.hasPrefix("#"), let code = UInt32(name.dropFirst()) {
                    replacement = Unicode.Scalar(code).map { String(Character($0)) }
                }
                if let replacement {
                    result += replacement
                    rest = after[after.index(after: end)...]
                    continue
                }
            }
            result += "&"
            rest = after
        }
        return result + rest
    }

    /// The contents of the elements that start with `open` and end with `close`.
    static func elements(in html: String, open: String, close: String, limit: Int = 50) -> [String] {
        var found: [String] = []
        var rest = html[...]
        while found.count < limit, let start = rest.range(of: open, options: .caseInsensitive) {
            guard let tagEnd = rest[start.upperBound...].firstIndex(of: ">"),
                  let end = rest[tagEnd...].range(of: close, options: .caseInsensitive) else { break }
            found.append(String(rest[rest.index(after: tagEnd)..<end.lowerBound]))
            rest = rest[end.upperBound...]
        }
        return found
    }
}
