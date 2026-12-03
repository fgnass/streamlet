import XCTest
@testable import StreamletFeeds

final class PageInterpreterTests: XCTestCase {
    private func candidates(_ fixture: String, url: String) throws -> [Candidate] {
        PageInterpreter.candidates(from: try Fixture.page(fixture), pageURL: URL(string: url)!)
    }

    func testByteFMTracksOfTheDay() throws {
        let tracks = try candidates("bytefm-tracks-des-tages.json", url: "https://www.byte.fm/blog/tracks-des-tages/")
        XCTAssertEqual(tracks.count, 20)
        let first = try XCTUnwrap(tracks.first?.readings.first)
        XCTAssertEqual(first.artists, ["Marsy"])
        XCTAssertEqual(first.title, "You Can You Can’t")

        // No "von": the artist must come from the context
        let nightingale = try XCTUnwrap(tracks[1].readings.first)
        XCTAssertEqual(nightingale.artists, [])
        XCTAssertEqual(nightingale.title, "The Nightingale")
        XCTAssertTrue(nightingale.context?.contains("Julee Cruise") == true)

        let names = tracks.compactMap { $0.readings.first }
        XCTAssertTrue(names.contains(TrackRef(artists: ["Kali Uchis", "Helado Negro"], title: "Largate", context: names.first { $0.title == "Largate" }?.context)))
        XCTAssertTrue(names.contains { $0.title == "People, I Hope You Know The World Is Ending." && $0.artists == ["Noga Erez"] })
        XCTAssertTrue(names.contains { $0.artists == ["Die Liga der gewöhnlichen Gentlemen"] })
    }

    func testByteFMAlbumsOfTheWeek() throws {
        let albums = try candidates("bytefm-alben-der-woche.json", url: "https://www.byte.fm/blog/alben-der-woche/").compactMap(\.album)
        XCTAssertEqual(albums.count, 20)
        XCTAssertEqual(albums[0], AlbumRef(artists: ["DJ Sadface"], title: "Reiche Eltern für alle"))
        XCTAssertEqual(albums[1], AlbumRef(artists: ["Lael Neale"], title: "As Killers Do"))
        XCTAssertTrue(albums.contains(AlbumRef(artists: ["Sylvan Esso"], title: "Ow ∞")))
    }

    func testByteFMShowPlaylist() throws {
        let tracks = try candidates("bytefm-show-playlist.json",
                                    url: "https://www.byte.fm/sendungen/bytefm-charts/2026-06-30/09/2026-woche-26/")
        XCTAssertEqual(tracks.count, 17)
        XCTAssertEqual(tracks[0].readings, [TrackRef(artists: ["Zoh Amba"], title: "Southern Soil")])
        XCTAssertEqual(tracks[6].readings, [TrackRef(artists: ["Lee „Scratch“ Perry", "Mouse On Mars"], title: "To The Rescue")])
    }

    func testYouTubeSetWithTitleFirst() throws {
        // VIENE writes "Title - Artist". YouTube's recognized songs tell the order.
        let tracks = try candidates("youtube-viene.json", url: "https://www.youtube.com/watch?v=sMm0Qc1HQRU")
        XCTAssertEqual(tracks.count, 21)
        XCTAssertEqual(tracks[0].readings, [TrackRef(artists: ["Lofi Cassette"], title: "True")])
        XCTAssertEqual(tracks[2].readings, [TrackRef(artists: ["Haus Geek"], title: "Higher")])
        XCTAssertEqual(tracks[1].offset, 205)
        XCTAssertEqual(tracks.last?.offset, 3494)
    }

    func testYouTubeSetWithArtistFirst() throws {
        let tracks = try candidates("youtube-lika.json", url: "https://www.youtube.com/watch?v=EPMql3dljqU&t=4210s")
        XCTAssertEqual(tracks.count, 18)
        XCTAssertEqual(tracks[0].readings, [TrackRef(artists: ["kryptogram"], title: "How Long Have You Been Away?", version: "Extended Mix")])
        XCTAssertEqual(tracks[2].readings, [TrackRef(artists: ["Kapote", "Sam Ruffillo"], title: "La La Tune", version: "A-Trak Remix")])
        XCTAssertEqual(tracks.last?.readings, [TrackRef(artists: ["Djomood", "Boreal"], title: "Drift Away")])
        XCTAssertEqual(tracks.last?.offset, 4154)
    }

    func testYouTubeChaptersWhenDescriptionHasNoList() throws {
        var video = try XCTUnwrap(Fixture.page("youtube-lika.json").youtube)
        video.description = "No track list here."
        let tracks = PageInterpreter.candidates(from: PageData(youtube: video), pageURL: URL(string: "https://www.youtube.com/watch?v=x")!)
        XCTAssertEqual(tracks.count, 18)
        XCTAssertEqual(tracks[1].offset, 265)
    }

    func testSpotifyEmbed() throws {
        let tracks = try candidates("spotify-embed-playlist.json", url: "https://open.spotify.com/playlist/2OO8YkXx44lk0qDzcffRLh")
        XCTAssertEqual(tracks.count, 100)
        XCTAssertEqual(tracks[1].readings, [TrackRef(artists: ["Monkey Safari", "DJ Island"], title: "Sometimes")])
        XCTAssertEqual(tracks[2].readings.first?.version, "A-Trak Remix")
        XCTAssertEqual(tracks[0].knownLinks, [ServiceLink(service: .spotify, url: URL(string: "https://open.spotify.com/track/5H7NVUGfw8fstj1LWJ0wXo")!)])
    }

    func testNTSTracks() {
        let data = PageData(ntsTracks: [
            NTSTrack(artist: "Daphne, Danny Tenaglia", title: "When You Love Someone (Danny Tenaglia Never Do Dub Mix)", offset: 125, deezerID: "3135556"),
            NTSTrack(artist: "", title: "Unknown")
        ])
        let candidates = PageInterpreter.candidates(from: data, pageURL: URL(string: "https://www.nts.live/shows/a/episodes/b")!)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.readings.first?.artists, ["Daphne", "Danny Tenaglia"])
        XCTAssertEqual(candidates.first?.readings.first?.title, "When You Love Someone")
        XCTAssertEqual(candidates.first?.readings.first?.version, "Danny Tenaglia Never Do Dub Mix")
        XCTAssertEqual(candidates.first?.offset, 125)
        XCTAssertEqual(candidates.first?.knownLinks.first?.url, URL(string: "https://www.deezer.com/track/3135556"))
    }
}
