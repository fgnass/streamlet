import Foundation

/// Turns the raw data of a page into queue candidates.
public enum PageInterpreter {
    public static func candidates(from data: PageData, pageURL: URL) -> [Candidate] {
        if let posts = data.bytefmPosts {
            return pageURL.path.contains("/alben-der-woche")
                ? posts.compactMap(byteFMAlbum)
                : posts.compactMap(byteFMTrack)
        }
        if let rows = data.bytefmPlaylist {
            return rows.compactMap(byteFMPlaylistTrack)
        }
        if let video = data.youtube {
            return youTubeTracks(video)
        }
        if let tracks = data.spotifyTracks {
            return tracks.compactMap(spotifyTrack)
        }
        if let tracks = data.ntsTracks {
            return tracks.compactMap(ntsTrack)
        }
        return []
    }

    // MARK: NTS

    static func ntsTrack(_ track: NTSTrack) -> Candidate? {
        let artist = Normalizer.clean(track.artist), title = Normalizer.clean(track.title)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        var links: [ServiceLink] = []
        if let id = track.deezerID, !id.isEmpty, id.count <= 20, id.allSatisfy(\.isNumber),
           let url = URL(string: "https://www.deezer.com/track/\(id)") {
            links.append(ServiceLink(service: .deezer, url: url))
        }
        let offset = track.offset.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return Candidate(item: .track([TracklistParser.track(artist: artist, title: title)]), knownLinks: links, offset: offset)
    }

    // MARK: byte.fm

    /// The first quoted text: „…“ (German), “…” or "…". Returns the quote and the text after it.
    private static let quoted = Pattern(#"(?:„([^“”"]+)[“”"]|“([^”]+)”|"([^"]+)")(.*)$"#)
    private static let byArtist = Pattern(#"^\s*von\s+(.+?)[\s.!:]*$"#)
    private static let artistAndAlbum = Pattern(#"^(.+?)\s+[-–—]\s+[„“"]([^“”"]+)[“”"]"#)

    /// "Teaser: „Title“ von Artist". Some posts name the artist only in the text
    /// ("„The Nightingale“: Julee Cruise wäre heute 70"): then the title and teaser
    /// are the context that a search result's artist must occur in.
    static func byteFMTrack(_ post: ByteFMPost) -> Candidate? {
        let title = Normalizer.clean(post.title)
        guard let m = quoted.firstMatch(in: title),
              let name = m[1] ?? m[2] ?? m[3]
        else { return nil }
        let parts = Normalizer.splitTitle(name)
        var artists: [String] = []
        if let rest = m[4], let by = byArtist.firstMatch(in: rest), let names = by[1] {
            artists = Normalizer.splitArtists(names)
        }
        let track = TrackRef(artists: artists + parts.featured, title: parts.title, version: parts.version,
                             context: title + " " + post.teaser)
        return Candidate(item: .track([track]))
    }

    /// "Artist – „Album“ (Album der Woche)"
    static func byteFMAlbum(_ post: ByteFMPost) -> Candidate? {
        guard let m = artistAndAlbum.firstMatch(in: Normalizer.clean(post.title)),
              let artist = m[1], let album = m[2]
        else { return nil }
        return Candidate(item: .album(AlbumRef(artists: Normalizer.splitArtists(artist), title: album)))
    }

    /// "Artist / Title\nAlbum / Label", the title in bold.
    static func byteFMPlaylistTrack(_ row: ByteFMPlaylistRow) -> Candidate? {
        let first = Normalizer.clean(row.text.components(separatedBy: .newlines).first ?? "")
        let bold = Normalizer.clean(row.bold)
        let artist: String, title: String
        if !bold.isEmpty, first.hasSuffix(" / " + bold) {
            artist = String(first.dropLast(bold.count + 3))
            title = bold
        } else if let range = first.range(of: " / ") {
            artist = String(first[..<range.lowerBound])
            title = String(first[range.upperBound...])
        } else {
            return nil
        }
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        return Candidate(item: .track([TracklistParser.track(artist: artist, title: title)]))
    }

    // MARK: YouTube

    /// The track list of a video. The description has the full lines. When it has no
    /// track list, the chapters can still have one.
    static func youTubeTracks(_ video: YouTubeVideo) -> [Candidate] {
        let known = video.music.map { (artist: $0.artist, title: $0.title) }
        var lines = TracklistParser.lines(in: video.description)
        if lines.count < 2 {
            lines = video.chapters.flatMap { chapter in
                TracklistParser.parts(of: Normalizer.clean(chapter.title)).map {
                    TracklistParser.Line(offset: chapter.start, left: $0.0, right: $0.1)
                }
            }
        }
        return TracklistParser.candidates(for: lines, known: known)
    }

    // MARK: Spotify

    static func spotifyTrack(_ track: SpotifyTrack) -> Candidate? {
        let parts = Normalizer.splitTitle(track.title)
        let artists = Normalizer.splitArtists(track.artists)
        guard !parts.title.isEmpty, !artists.isEmpty else { return nil }
        var links: [ServiceLink] = []
        let uri = track.uri.split(separator: ":")
        if uri.count == 3, uri[1] == "track", let url = URL(string: "https://open.spotify.com/track/\(uri[2])") {
            links.append(ServiceLink(service: .spotify, url: url))
        }
        let ref = TrackRef(artists: artists + parts.featured, title: parts.title, version: parts.version)
        return Candidate(item: .track([ref]), knownLinks: links)
    }
}
