import Foundation

/// The parts of reading a page with a language model that need no model: the text it
/// reads, the pieces that fit its context, and the candidates it gives.
public enum ModelReading {
    /// The text of a page as the generic extractor reads it: lines in reading order.
    /// Cards with an artist and a title become one line each.
    public static func text(of page: GenericPage) -> String {
        var lines: [String] = []
        for part in page.parts {
            if let artist = part.artist, let title = part.title {
                lines.append(Normalizer.clean(artist) + " – " + Normalizer.clean(title)
                             + (part.kind == "album" ? " (album)" : ""))
            }
            lines += (part.lines ?? []).map(Normalizer.clean).filter { !$0.isEmpty }
        }
        return lines.joined(separator: "\n")
    }

    /// Splits a text into pieces of at most `limit` characters, at line ends.
    /// A single longer line is cut.
    public static func chunks(of text: String, limit: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(line.prefix(limit))
            if !current.isEmpty, current.count + 1 + line.count > limit {
                chunks.append(current)
                current = ""
            }
            current += current.isEmpty ? line : "\n" + line
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// A song or album that the model names. Nil without an artist or a title.
    public static func candidate(artist: String, title: String, isAlbum: Bool) -> Candidate? {
        let artist = Normalizer.clean(artist), title = unquoted(Normalizer.clean(title))
        guard !artist.isEmpty, !title.isEmpty, artist.count <= 200, title.count <= 200 else { return nil }
        if isAlbum {
            let artists = Normalizer.splitArtists(artist)
            guard !artists.isEmpty else { return nil }
            return Candidate(item: .album(AlbumRef(artists: artists, title: title)))
        }
        return Candidate(item: .track([TracklistParser.track(artist: artist, title: title)]))
    }

    /// "„Title“" -> "Title"
    private static func unquoted(_ text: String) -> String {
        let quotes = CharacterSet(charactersIn: "\"“”„‘’'«»")
        return text.trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespaces)
    }
}
