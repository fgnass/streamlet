import XCTest
@testable import StreamletFeeds

final class PageRouteTests: XCTestCase {
    private func route(_ text: String) -> PageRoute? {
        PageRoute.route(for: URL(string: text)!)
    }

    func testByteFM() {
        XCTAssertEqual(route("https://www.byte.fm/blog/tracks-des-tages/")?.extractor, .bytefmPosts)
        XCTAssertEqual(route("https://www.byte.fm/blog/alben-der-woche/page/2/")?.extractor, .bytefmPosts)
        XCTAssertEqual(route("https://www.byte.fm/sendungen/bytefm-charts/2026-06-30/09/2026-woche-26/")?.extractor, .bytefmPlaylist)
        XCTAssertEqual(route("https://www.byte.fm/")?.extractor, .generic)
    }

    func testYouTube() {
        let expected = URL(string: "https://www.youtube.com/watch?v=EPMql3dljqU")!
        XCTAssertEqual(route("https://www.youtube.com/watch?v=EPMql3dljqU&t=4210s"), PageRoute(loadURL: expected, extractor: .youtube))
        XCTAssertEqual(route("https://youtu.be/EPMql3dljqU?t=12")?.loadURL, expected)
        XCTAssertEqual(route("https://m.youtube.com/watch?v=EPMql3dljqU")?.loadURL, expected)
        XCTAssertEqual(route("https://www.youtube.com/live/EPMql3dljqU")?.loadURL, expected)
        // YouTube Music is a service: its pages have no description with a track list
        XCTAssertEqual(route("https://music.youtube.com/watch?v=EPMql3dljqU")?.extractor, .generic)
        XCTAssertEqual(route("https://www.youtube.com/watch?v=bad%20id")?.extractor, .generic)
    }

    func testSpotify() {
        let embed = URL(string: "https://open.spotify.com/embed/playlist/37i9dQZEVXcABC")!
        XCTAssertEqual(route("https://open.spotify.com/playlist/37i9dQZEVXcABC?si=123"), PageRoute(loadURL: embed, extractor: .spotifyEmbed))
        XCTAssertEqual(route("https://open.spotify.com/intl-de/playlist/37i9dQZEVXcABC")?.loadURL, embed)
        XCTAssertEqual(route("https://open.spotify.com/album/1MWftRE93yPHqt6Q30GO0L")?.loadURL,
                       URL(string: "https://open.spotify.com/embed/album/1MWftRE93yPHqt6Q30GO0L")!)
        XCTAssertEqual(route("https://open.spotify.com/artist/184mGxeseZkY2w05Nr4Tui")?.extractor, .generic)
    }

    func testNTS() {
        let episode = URL(string: "https://www.nts.live/shows/bahamian-moor/episodes/bahamian-moor-28th-may-2022")!
        XCTAssertEqual(route("https://nts.live/shows/bahamian-moor/episodes/bahamian-moor-28th-may-2022?x=1"),
                       PageRoute(loadURL: episode, extractor: .ntsEpisode))
        XCTAssertEqual(route("https://www.nts.live/shows/bahamian-moor")?.extractor, .generic)
    }

    func testOtherPages() {
        let url = URL(string: "https://sayitwithgarageflowers.com/")!
        XCTAssertEqual(PageRoute.route(for: url), PageRoute(loadURL: url, extractor: .generic))
    }

    func testOtherSchemes() {
        XCTAssertNil(route("file:///etc/passwd"))
        XCTAssertNil(route("javascript:alert(1)"))
    }
}
