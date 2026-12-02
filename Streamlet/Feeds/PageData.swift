import Foundation

/// The raw data that the extraction script reads from a page. Exactly one field is set.
/// The script only collects text: all parsing happens in `PageInterpreter`.
public struct PageData: Codable, Equatable {
    public var bytefmPosts: [ByteFMPost]?
    public var bytefmPlaylist: [ByteFMPlaylistRow]?
    public var youtube: YouTubeVideo?
    public var spotifyTracks: [SpotifyTrack]?

    public init(bytefmPosts: [ByteFMPost]? = nil, bytefmPlaylist: [ByteFMPlaylistRow]? = nil,
                youtube: YouTubeVideo? = nil, spotifyTracks: [SpotifyTrack]? = nil) {
        self.bytefmPosts = bytefmPosts
        self.bytefmPlaylist = bytefmPlaylist
        self.youtube = youtube
        self.spotifyTracks = spotifyTracks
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
