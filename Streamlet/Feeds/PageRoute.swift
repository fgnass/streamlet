import Foundation

/// The function of the extraction script that reads a kind of page.
public enum PageExtractor: String, Codable {
    case bytefmPosts
    case bytefmPlaylist
    case youtube
    case spotifyEmbed
    /// An episode of an NTS show: its track list from NTS's API
    case ntsEpisode
    /// Any other page: structured data, embedded players and track lists in the text
    case generic
}

/// How Streamlet reads tracks from a URL: the page to load and the extractor for it.
public struct PageRoute: Equatable {
    public var loadURL: URL
    public var extractor: PageExtractor

    /// The route for a URL that the user gives, or nil for a URL that is not a web page.
    public static func route(for url: URL) -> PageRoute? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased()
        else { return nil }
        let path = url.path

        func isHost(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

        if isHost("byte.fm") {
            if path.hasPrefix("/blog/tracks-des-tages") || path.hasPrefix("/blog/alben-der-woche") {
                return PageRoute(loadURL: url, extractor: .bytefmPosts)
            }
            if path.hasPrefix("/sendungen/") {
                return PageRoute(loadURL: url, extractor: .bytefmPlaylist)
            }
        }

        if isHost("nts.live") {
            // "/shows/<show>/episodes/<episode>"
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 4, parts[0] == "shows", parts[2] == "episodes", isID(parts[1]), isID(parts[3]) {
                return PageRoute(loadURL: URL(string: "https://www.nts.live/shows/\(parts[1])/episodes/\(parts[3])")!,
                                 extractor: .ntsEpisode)
            }
        }

        if let id = youTubeVideoID(url), host != "music.youtube.com" {
            return PageRoute(loadURL: URL(string: "https://www.youtube.com/watch?v=\(id)")!, extractor: .youtube)
        }

        if host == "open.spotify.com" {
            // "/intl-de/playlist/ID" or "/playlist/ID", also "/embed/playlist/ID"
            let parts = path.split(separator: "/").map(String.init).filter { !$0.hasPrefix("intl-") && $0 != "embed" }
            if parts.count >= 2, ["playlist", "album"].contains(parts[0]), isID(parts[1]) {
                return PageRoute(loadURL: URL(string: "https://open.spotify.com/embed/\(parts[0])/\(parts[1])")!,
                                 extractor: .spotifyEmbed)
            }
        }
        return PageRoute(loadURL: url, extractor: .generic)
    }

    /// The video id of a YouTube link: watch?v=, youtu.be/, /live/ or /shorts/.
    public static func youTubeVideoID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let id: String?
        if host == "youtu.be" {
            id = url.pathComponents.dropFirst().first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            let parts = url.pathComponents
            if parts.count >= 3, ["live", "shorts", "embed"].contains(parts[1]) {
                id = parts[2]
            } else {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            }
        } else {
            id = nil
        }
        guard let id, isID(id) else { return nil }
        return id
    }

    private static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
