import XCTest
@testable import StreamletFeeds

final class GenericReaderTests: XCTestCase {
    private func embed(_ text: String) -> Embed? {
        Embed(url: URL(string: text)!)
    }

    func testEmbeds() {
        XCTAssertEqual(embed("https://www.youtube.com/embed/n-dLSiWIGFQ?version=3&rel=1"), .youtube(videoID: "n-dLSiWIGFQ"))
        XCTAssertEqual(embed("https://www.youtube-nocookie.com/embed/n-dLSiWIGFQ"), .youtube(videoID: "n-dLSiWIGFQ"))
        XCTAssertEqual(embed("https://youtu.be/n-dLSiWIGFQ"), .youtube(videoID: "n-dLSiWIGFQ"))
        XCTAssertNil(embed("https://music.youtube.com/watch?v=n-dLSiWIGFQ"))
        XCTAssertEqual(embed("https://open.spotify.com/embed/track/4mVoC06RlRikmCe6JiDgwa?si=ecf1&utm_source=oembed"),
                       .spotify(kind: "track", id: "4mVoC06RlRikmCe6JiDgwa"))
        XCTAssertEqual(embed("https://open.spotify.com/intl-de/album/0QYXOxreBxzZZ6XduyDCtZ"),
                       .spotify(kind: "album", id: "0QYXOxreBxzZZ6XduyDCtZ"))
        XCTAssertNil(embed("https://open.spotify.com/artist/0uJDO6D3f0HcEA96lElNQk"))
        XCTAssertEqual(embed("https://www.deezer.com/de/track/3135556"), .deezer(kind: "track", id: "3135556"))
        XCTAssertEqual(embed("https://widget.deezer.com/widget/dark/album/302127"), .deezer(kind: "album", id: "302127"))
        XCTAssertEqual(embed("https://glassmodern.bandcamp.com/album/in-a-strange-place?from=embed"),
                       .bandcampPage(URL(string: "https://glassmodern.bandcamp.com/album/in-a-strange-place")!))
        XCTAssertNil(embed("https://glassmodern.bandcamp.com/music"))
        let player = "https://bandcamp.com/EmbeddedPlayer/v=2/track=776917821/album=1638316783/size=large/"
        XCTAssertEqual(embed(player), .bandcampPlayer(URL(string: player)!))
        XCTAssertEqual(EmbedReader.bandcampTrackID(URL(string: player)!), "776917821")
        XCTAssertNil(embed("https://example.com/track/1"))
    }

    func testTextListsAndEmbedsInPageOrder() {
        let page = GenericPage(parts: [
            .init(lines: ["My favourite songs of the week – a list."]),
            .init(lines: ["Big Thief - Vampire Empire", "Wet Leg – Chaise Longue", "Fontaines D.C. — Starburster (Radio Edit)"]),
            .init(link: "https://www.youtube.com/embed/n-dLSiWIGFQ", title: "YouTube video player"),
            .init(link: "https://example.com/about", title: "About"),
            .init(lines: ["He played it twice - and then he left the room in a hurry without a word."]),
            .init(link: "https://youtu.be/n-dLSiWIGFQ", title: "the same video again"),
            .init(lines: ["1. Lael Neale – I Wanna Be Unwound", "2. Lael Neale – As Killers Do"])
        ])
        let items = GenericReader.items(from: page)
        XCTAssertEqual(items.count, 3)
        guard items.count == 3, case .candidates(let list) = items[0], case .embed(let video, _) = items[1],
              case .candidates(let numbered) = items[2] else { return XCTFail("Unexpected items: \(items)") }
        XCTAssertEqual(list.map(\.readings.first?.title), ["Vampire Empire", "Chaise Longue", "Starburster"])
        XCTAssertEqual(list[2].readings.first?.version, "Radio Edit")
        XCTAssertEqual(video, .youtube(videoID: "n-dLSiWIGFQ"))
        XCTAssertEqual(numbered.count, 2)
    }

    func testCardsBetweenOtherText() {
        var lines: [String] = []
        for (artist, title) in [("Chalk", "Asking"), ("Bantu Spaceship", "Bantu Cakes"), ("Championne", "Bilboquet"), ("mega cat", "Rat Fight")] {
            lines += ["\(artist) - \(title)", "3/29/2024", "Listen Now", "Today's Song of the Day is \"\(title)\" by \(artist), from the 2024 album on a label."]
        }
        let items = GenericReader.items(from: GenericPage(parts: [.init(lines: lines)]))
        let names = items.flatMap { item -> [String] in
            guard case .candidates(let list) = item else { return [] }
            return list.compactMap { $0.readings.first?.displayName }
        }
        XCTAssertEqual(names, ["Chalk – Asking", "Bantu Spaceship – Bantu Cakes", "Championne – Bilboquet", "mega cat – Rat Fight"])
        // Lines at irregular distances are no cards.
        let scattered = ["Chalk - Asking", "x", "Bantu Spaceship - Bantu Cakes", "x", "x", "x", "x", "x", "x", "Championne - Bilboquet",
                         "mega cat - Rat Fight", "x", "x", "x", "x", "x", "x", "x", "x", "x", "x", "x", "Four Tet - Loved"]
        XCTAssertTrue(GenericReader.items(from: GenericPage(parts: [.init(lines: scattered)])).isEmpty)
        // Fewer than four are no list.
        XCTAssertTrue(GenericReader.items(from: GenericPage(parts: [.init(lines: Array(lines.prefix(12)))])).isEmpty)
    }

    func testLabeledCards() {
        // Cards with class names "artist" and "album", between the reviews (HHV Mag)
        let page = GenericPage(parts: [
            .init(lines: ["Die 50 besten Alben des Jahres"]),
            .init(title: "Inferno", artist: "Boards Of Canada", kind: "album"),
            .init(lines: ["Warp • 2026 • ab 49.99€", "Mit Inferno öffnen Boards of Canada erneut die Tore."]),
            .init(title: "Somewhere Good", artist: "Tara Clerkin Trio", kind: "album"),
            .init(title: "Asking", artist: "Chalk", kind: "track"),
            .init(title: " ", artist: "Nobody", kind: "album")
        ])
        XCTAssertEqual(GenericReader.items(from: page), [
            .candidates([Candidate(item: .album(AlbumRef(artists: ["Boards Of Canada"], title: "Inferno")))]),
            .candidates([Candidate(item: .album(AlbumRef(artists: ["Tara Clerkin Trio"], title: "Somewhere Good")))]),
            .candidates([Candidate(item: .track([TracklistParser.track(artist: "Chalk", title: "Asking")]))])
        ])
    }

    func testProseIsNoList() {
        let page = GenericPage(parts: [.init(lines: [
            "The album – his fourth – came out in May.",
            "It sounds great.",
            "Highlights - many."
        ])])
        XCTAssertTrue(GenericReader.items(from: page).isEmpty)
    }

    func testQuotedTitles() {
        let page = GenericPage(parts: [
            .init(lines: ["“One Stop”", "Aldous Harding", "By", "Emma Madden", "March 3, 2026"]),
            .init(lines: ["A long text about the song, with a quote: “I wrote it in a day,” she says, and more."]),
            .init(lines: ["Wet Leg: “Chaise Longue”"]),
            .init(lines: ["Big Thief – “Vampire Empire” (Live)"])
        ])
        let names = GenericReader.items(from: page).flatMap { item -> [String] in
            guard case .candidates(let list) = item else { return [] }
            return list.compactMap { $0.readings.first?.displayName }
        }
        XCTAssertEqual(names, ["Aldous Harding – One Stop", "Wet Leg – Chaise Longue", "Big Thief – Vampire Empire (Live)"])
    }

    func testFewQuotedTitlesAreNoList() {
        let page = GenericPage(parts: [.init(lines: ["“One Stop”", "Aldous Harding", "Some text."])])
        XCTAssertTrue(GenericReader.items(from: page).isEmpty)
    }

    func testHeadingAndYear() {
        let line = GenericReader.trackLine("Records Revisited: Joanna Newsom – Ys (2006)")?.line
        XCTAssertEqual(line?.left, "Joanna Newsom")
        XCTAssertEqual(line?.right, "Ys")
    }

    func testDatesAndScoresAreNoTracks() {
        let page = GenericPage(parts: [.init(lines: ["Released – 21 May 1997", "Pitchfork – 10/10", "Paste – 100/100", "Recorded – March 3, 2026"])])
        XCTAssertTrue(GenericReader.items(from: page).isEmpty)
    }

    func testStructuredDataWins() throws {
        let html = String(decoding: try Fixture.data("bandcamp-album.html"), as: UTF8.self)
        let scripts = GenericReader.elements(in: html, open: "<script type=\"application/ld+json\"", close: "</script>")
        let page = GenericPage(structured: scripts, parts: [.init(link: "https://youtu.be/n-dLSiWIGFQ")])
        XCTAssertEqual(GenericReader.items(from: page),
                       [.candidates([Candidate(item: .album(AlbumRef(artists: ["Stefano Guzzetti"], title: "In A Strange Place")))])])
    }

    func testStructuredTracks() {
        let json = #"""
        {"@context":"https://schema.org","@graph":[{"@type":"WebPage","name":"Playlist"},
         {"@type":"MusicPlaylist","name":"Best of","track":[
           {"@type":"MusicRecording","name":"Vampire Empire","byArtist":{"@type":"MusicGroup","name":"Big Thief"}},
           {"@type":"MusicRecording","name":"Love &amp; Hate (Live)","byArtist":[{"name":"A"},{"name":"B"}]},
           {"@type":"MusicRecording","name":"No Artist"}]}]}
        """#
        let candidates = GenericReader.structuredCandidates([json, "not json"])
        XCTAssertEqual(candidates.map(\.readings.first?.displayName), ["Big Thief – Vampire Empire", "A, B – Love & Hate (Live)"])
    }

    func testMergeKeepsFirstAndAddsLinks() {
        let youtube = ServiceLink(service: .youtubeMusic, url: URL(string: "https://music.youtube.com/watch?v=n-dLSiWIGFQ")!)
        let spotify = ServiceLink(service: .spotify, url: URL(string: "https://open.spotify.com/track/4mVoC06RlRikmCe6JiDgwa")!)
        let merged = GenericReader.merge([
            Candidate(item: .track([TrackRef(artists: ["Andy Strickland"], title: "Don’t Get Me Started")]), knownLinks: [youtube]),
            Candidate(item: .track([TrackRef(artists: ["Andy Strickland"], title: "Have-A-Go Henry")])),
            Candidate(item: .track([TrackRef(artists: ["Andy Strickland"], title: "Don't Get Me Started")]), knownLinks: [spotify])
        ])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first?.readings.first?.title, "Don’t Get Me Started")
        XCTAssertEqual(merged.first?.knownLinks, [youtube, spotify])
    }

    func testDecodeEntities() {
        XCTAssertEqual(GenericReader.decodeEntities("Don&#8217;t &amp; &quot;x&quot; &#x41; &bogus; a & b"), "Don’t & \"x\" A &bogus; a & b")
    }

    // MARK: Services

    func testYouTubeOEmbed() throws {
        let candidates = EmbedReader.youTube(try Fixture.data("youtube-oembed.json"), videoID: "n-dLSiWIGFQ")
        XCTAssertEqual(candidates.first?.readings.first?.displayName, "Andy Strickland – Don’t Get Me Started")
        XCTAssertEqual(candidates.first?.knownLinks, [ServiceLink(service: .youtubeMusic, url: URL(string: "https://music.youtube.com/watch?v=n-dLSiWIGFQ")!)])
    }

    func testVideoTitles() {
        func name(_ title: String, _ channel: String = "") -> String? { VideoTitle.track(title: title, channel: channel)?.displayName }
        XCTAssertEqual(name("Wet Leg - Chaise Longue (Official Video)", "Wet Leg"), "Wet Leg – Chaise Longue")
        XCTAssertEqual(name("Chaise Longue - Wet Leg [HD]", "Wet Leg"), "Wet Leg – Chaise Longue")
        XCTAssertEqual(name("Chaise Longue", "Wet Leg - Topic"), "Wet Leg – Chaise Longue")
        XCTAssertEqual(name("“Starburster” | Live at KEXP", "KEXP"), "KEXP – Starburster")
        XCTAssertEqual(name("Fontaines D.C.: \"Starburster\" (Official Music Video)"), "Fontaines D.C. – Starburster")
        XCTAssertEqual(name("Song (Remix)", "AdeleVEVO"), "Adele – Song (Remix)")
        XCTAssertEqual(name("Sing-Sing 'I'll Be' (2026 Remaster) Lyric Visualiser", "Sing-Sing"), "Sing-Sing – I'll Be")
        XCTAssertNil(name("Untitled"))
    }

    func testSpotifyTrack() throws {
        let candidates = EmbedReader.spotify(try Fixture.data("spotify-embed-track.html"), kind: "track")
        XCTAssertEqual(candidates.first?.readings.first?.displayName, "Andy Strickland – Don't Get Me Started")
        XCTAssertEqual(candidates.first?.knownLinks.first?.url, URL(string: "https://open.spotify.com/track/4mVoC06RlRikmCe6JiDgwa"))
    }

    func testSpotifyAlbumAndPlaylist() throws {
        let data = try Fixture.data("spotify-embed-album.html")
        XCTAssertEqual(EmbedReader.spotify(data, kind: "album").first?.album, AlbumRef(artists: ["Lael Neale"], title: "As Killers Do"))
        // A playlist page has the same track list.
        let tracks = EmbedReader.spotify(data, kind: "playlist")
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks.first?.readings.first?.displayName, "Lael Neale – I Wanna Be Unwound")
    }

    func testDeezerTrack() throws {
        let candidates = EmbedReader.deezer(try Fixture.data("deezer-track.json"), kind: "track")
        XCTAssertEqual(candidates.first?.readings.first?.displayName, "Daft Punk – Harder, Better, Faster, Stronger")
        XCTAssertEqual(candidates.first?.knownLinks.first?.url, URL(string: "https://www.deezer.com/track/3135556"))
        XCTAssertTrue(EmbedReader.deezer(Data(#"{"error":{"code":800}}"#.utf8), kind: "track").isEmpty)
    }

    func testBandcampPlayer() throws {
        let data = try Fixture.data("bandcamp-player.html")
        let track = EmbedReader.bandcampPlayer(data, trackID: "776917821")
        XCTAssertEqual(track.first?.readings.first?.title, "Love's Riddle")
        XCTAssertEqual(track.first?.readings.first?.artists, ["Stefano Guzzetti", "Emma Anderson", "Heidi Berry"])
        let album = EmbedReader.bandcampPlayer(data, trackID: nil)
        XCTAssertEqual(album.first?.album, AlbumRef(artists: ["Stefano Guzzetti"], title: "In A Strange Place"))
    }

    func testBandcampPage() throws {
        let candidates = EmbedReader.bandcampPage(try Fixture.data("bandcamp-album.html"))
        XCTAssertEqual(candidates.first?.album, AlbumRef(artists: ["Stefano Guzzetti"], title: "In A Strange Place"))
    }
}
