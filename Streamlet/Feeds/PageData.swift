import Foundation

/// The raw data that the extraction script reads from a page. Exactly one field is set.
/// The script only collects text: all parsing happens in `PageInterpreter`.
public struct PageData: Codable, Equatable {
    public var bytefmPosts: [ByteFMPost]?
    public var bytefmPlaylist: [ByteFMPlaylistRow]?
    public var youtube: YouTubeVideo?
    public var spotifyTracks: [SpotifyTrack]?
    public var generic: GenericPage?
    public var ntsTracks: [NTSTrack]?

    public init(bytefmPosts: [ByteFMPost]? = nil, bytefmPlaylist: [ByteFMPlaylistRow]? = nil,
                youtube: YouTubeVideo? = nil, spotifyTracks: [SpotifyTrack]? = nil, generic: GenericPage? = nil,
                ntsTracks: [NTSTrack]? = nil) {
        self.ntsTracks = ntsTracks
        self.bytefmPosts = bytefmPosts
        self.bytefmPlaylist = bytefmPlaylist
        self.youtube = youtube
        self.spotifyTracks = spotifyTracks
        self.generic = generic
    }

    /// Data from a web page: a JSON object of limited size.
    public static func decode(_ data: Data) -> PageData? {
        guard data.count <= 2_000_000 else { return nil }
        return try? JSONDecoder().decode(PageData.self, from: data)
    }
}

/// A post in a blog list of byte.fm.
public struct ByteFMPost: Codable, Equatable {
    /// "Fehlende Worte: „You Can You Can’t“ von Marsy"
    public var title: String
    public var teaser: String
    public var url: String
}

/// A row of a byte.fm show playlist: "Artist / Title\nAlbum / Label", the title in bold.
public struct ByteFMPlaylistRow: Codable, Equatable {
    public var text: String
    public var bold: String
}

public struct YouTubeVideo: Codable, Equatable {
    public struct Chapter: Codable, Equatable {
        public var title: String
        public var start: TimeInterval
    }

    /// A song that YouTube recognized in the video, with a clear artist and title.
    public struct Song: Codable, Equatable {
        public var title: String
        public var artist: String
    }

    public var videoID: String
    public var title: String
    public var author: String
    public var description: String
    public var chapters: [Chapter]
    public var music: [Song]
}

/// A track of a Spotify embed page.
public struct SpotifyTrack: Codable, Equatable {
    public var title: String
    /// "Monkey Safari, DJ Island"
    public var artists: String
    /// "spotify:track:ID"
    public var uri: String
}

/// Any web page: its structured data and its content in reading order.
public struct GenericPage: Codable, Equatable {
    /// One piece of content: lines of text, a link or embedded player, or a card that
    /// names its artist and title.
    public struct Part: Codable, Equatable {
        public var lines: [String]?
        public var link: String?
        /// The text of the link, the title of the embedded player, or the title of the card.
        public var title: String?
        /// The artist of a card
        public var artist: String?
        /// "album" or "track", for a card
        public var kind: String?

        public init(lines: [String]? = nil, link: String? = nil, title: String? = nil,
                    artist: String? = nil, kind: String? = nil) {
            self.lines = lines
            self.link = link
            self.title = title
            self.artist = artist
            self.kind = kind
        }
    }

    /// The JSON-LD scripts of the page, as text.
    public var structured: [String]
    public var parts: [Part]

    public init(structured: [String] = [], parts: [Part] = []) {
        self.structured = structured
        self.parts = parts
    }
}

/// A track of an NTS episode.
public struct NTSTrack: Codable, Equatable {
    /// "Daphne, Danny Tenaglia"
    public var artist: String
    public var title: String
    /// Seconds from the start of the episode, when NTS knows it.
    public var offset: Double?
    public var deezerID: String?

    public init(artist: String, title: String, offset: Double? = nil, deezerID: String? = nil) {
        self.artist = artist
        self.title = title
        self.offset = offset
        self.deezerID = deezerID
    }
}
