import XCTest
@testable import StreamletFeeds

final class ModelReadingTests: XCTestCase {
    func testTextHasLinesAndCards() {
        let page = GenericPage(parts: [
            .init(lines: ["Tracks des Tages", "  Schlaflose Maus: „Tikus Insomnia“ von Naga Kirana "]),
            .init(link: "https://www.youtube.com/watch?v=n-dLSiWIGFQ", title: "Video"),
            .init(title: "Laura", artist: "Dorothy Ashby", kind: "track"),
            .init(title: "Afro-Harping", artist: "Dorothy Ashby", kind: "album"),
        ])
        XCTAssertEqual(ModelReading.text(of: page), """
            Tracks des Tages
            Schlaflose Maus: „Tikus Insomnia“ von Naga Kirana
            Dorothy Ashby – Laura
            Dorothy Ashby – Afro-Harping (album)
            """)
    }

    func testChunksBreakAtLines() {
        XCTAssertEqual(ModelReading.chunks(of: "aaa\nbbb\nccc", limit: 7), ["aaa\nbbb", "ccc"])
        XCTAssertEqual(ModelReading.chunks(of: "aaaaaaaaaa\nb", limit: 4), ["aaaa", "b"])
        XCTAssertEqual(ModelReading.chunks(of: "", limit: 4), [])
    }

    func testCandidates() {
        XCTAssertEqual(ModelReading.candidate(artist: "Kali Uchis, Helado Negro", title: "„Largate“", isAlbum: false)?.item,
                       .track([TrackRef(artists: ["Kali Uchis", "Helado Negro"], title: "Largate")]))
        XCTAssertEqual(ModelReading.candidate(artist: "Arab Strap", title: "Half-Told Tales", isAlbum: true)?.item,
                       .album(AlbumRef(artists: ["Arab Strap"], title: "Half-Told Tales")))
        XCTAssertNil(ModelReading.candidate(artist: " ", title: "Laura", isAlbum: false))
        XCTAssertNil(ModelReading.candidate(artist: "Dorothy Ashby", title: "\"\"", isAlbum: false))
    }
}
