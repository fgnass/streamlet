import XCTest
@testable import StreamletFeeds

final class MatcherTests: XCTestCase {
    private func hit(_ artist: String, _ title: String) -> SearchHit {
        SearchHit(artists: [artist], title: title, url: URL(string: "https://www.deezer.com/track/1")!)
    }

    func testSameTrackMatches() {
        let ref = TrackRef(artists: ["Marsy"], title: "You Can You Can’t")
        XCTAssertTrue(Matcher.matches(ref, hit("Marsy", "You Can You Can't")))
        XCTAssertFalse(Matcher.matches(ref, hit("Marcy Playground", "You Can You Can't")))
        XCTAssertFalse(Matcher.matches(ref, hit("Marsy", "Miss Wave")))
    }

    func testRemixMustMatch() {
        let remix = TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")
        XCTAssertTrue(Matcher.matches(remix, hit("Sam Ruffillo", "La La Tune (A-Trak Remix)")))
        XCTAssertTrue(Matcher.matches(remix, hit("Sam Ruffillo", "La La Tune (A-Trak Remix Extended Version)")))
        XCTAssertFalse(Matcher.matches(remix, hit("Sam Ruffillo", "La La Tune")))

        let original = TrackRef(artists: ["Tunng"], title: "Bullets")
        XCTAssertTrue(Matcher.matches(original, hit("Tunng", "Bullets")))
        XCTAssertFalse(Matcher.matches(original, hit("Tunng", "Bullets (Max Tundra Remix)")))
        XCTAssertFalse(Matcher.matches(original, hit("Tunng", "Bullets (Live)")))
    }

    func testSoftVersionsMatchEachOther() {
        let extended = TrackRef(artists: ["Nic Fanciulli"], title: "La Luna", version: "Extended Mix")
        XCTAssertTrue(Matcher.matches(extended, hit("Nic Fanciulli", "La Luna")))
        XCTAssertTrue(Matcher.matches(extended, hit("Nic Fanciulli", "La Luna (Radio Edit)")))
    }

    func testBestPrefersTheWantedVersion() {
        let extended = TrackRef(artists: ["Nic Fanciulli"], title: "La Luna", version: "Extended Mix")
        let hits = [hit("Nic Fanciulli", "La Luna (Radio Edit)"), hit("Nic Fanciulli", "La Luna (Extended Mix)"), hit("Nic Fanciulli", "La Luna")]
        XCTAssertEqual(Matcher.best(for: extended, in: hits)?.title, "La Luna (Extended Mix)")

        let plain = TrackRef(artists: ["Nic Fanciulli"], title: "La Luna")
        XCTAssertEqual(Matcher.best(for: plain, in: hits)?.title, "La Luna")
    }

    func testArtistVariants() {
        // Small spelling differences between sources
        XCTAssertTrue(Matcher.matches(TrackRef(artists: ["James Cole", "Ali Amelie"], title: "Close To Me", version: "G-LOVER Remix"),
                                      hit("Ali Amelia", "Close To Me (G-LOVER Remix)")))
        // "Foo" in "The Foo Band", like tokenMatch in bytespotting
        XCTAssertTrue(Matcher.matches(TrackRef(artists: ["Foo"], title: "Song"), hit("The Foo Band", "Song")))
        // Featured artists in the title count
        XCTAssertTrue(Matcher.matches(TrackRef(artists: ["Pharrell Williams"], title: "Get Lucky"),
                                      hit("Daft Punk", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)")))
        XCTAssertTrue(Matcher.matches(TrackRef(artists: ["Beyonce"], title: "Halo"), hit("Beyoncé", "Halo")))
    }

    func testContextDecidesWithoutArtist() {
        let ref = TrackRef(artists: [], title: "The Nightingale",
                           context: "„The Nightingale“: Julee Cruise wäre heute 70 Jahre alt")
        XCTAssertTrue(Matcher.matches(ref, hit("Julee Cruise", "The Nightingale")))
        XCTAssertFalse(Matcher.matches(ref, hit("Nightingale Choir", "The Nightingale")))
    }

    func testDeezerFixture() throws {
        let hits = DeezerAdapter.tracks(from: try Fixture.data("deezer-search-track.json"))
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { $0.url.host == "www.deezer.com" })
        let ref = TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")
        XCTAssertEqual(Matcher.best(for: ref, in: hits)?.title, "La La Tune (A-Trak Remix)")
    }

    func testDeezerTrackID() {
        XCTAssertEqual(DeezerAdapter.trackID(URL(string: "https://www.deezer.com/track/3316165831")!), "3316165831")
        XCTAssertEqual(DeezerAdapter.trackID(URL(string: "https://www.deezer.com/de/track/42?utm=x")!), "42")
        XCTAssertNil(DeezerAdapter.trackID(URL(string: "https://www.deezer.com/album/42")!))
        XCTAssertNil(DeezerAdapter.trackID(URL(string: "https://example.com/track/42")!))
        XCTAssertNil(DeezerAdapter.trackID(URL(string: "https://www.deezer.com/track/12a")!))
    }

    func testAlbumMatch() {
        let album = AlbumRef(artists: ["Lael Neale"], title: "As Killers Do")
        let url = URL(string: "https://www.deezer.com/album/1")!
        XCTAssertTrue(Matcher.matches(album, AlbumHit(artists: ["Lael Neale"], title: "As Killers Do (Deluxe Edition)", url: url, id: "1")))
        XCTAssertFalse(Matcher.matches(album, AlbumHit(artists: ["Lael Neale"], title: "Star Eaters Delight", url: url, id: "2")))
    }
}
