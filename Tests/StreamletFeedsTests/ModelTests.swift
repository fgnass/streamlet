import XCTest
@testable import StreamletFeeds

final class ModelTests: XCTestCase {
    func testQueueEntryRoundTrip() throws {
        let entry = QueueEntry(item: .track([TrackRef(artists: ["A"], title: "B")]),
                               origin: Origin(pageURL: URL(string: "https://www.byte.fm/")!),
                               sentTo: [.deezer], inPlaylist: [.deezer], sendTo: .spotify, destination: .playlist)
        let decoded = try JSONDecoder().decode(QueueEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(decoded, entry)
    }

    func testServiceForHost() {
        XCTAssertEqual(ServiceID.forHost("music.youtube.com"), .youtubeMusic)
        XCTAssertEqual(ServiceID.forHost("www.youtube.com"), .youtube)
        XCTAssertEqual(ServiceID.forHost("youtube.com"), .youtube)
        XCTAssertEqual(ServiceID.forHost("www.deezer.com"), .deezer)
        XCTAssertNil(ServiceID.forHost("notyoutube.com"))
    }

    func testOlderListStillLoads() throws {
        // Lists from before the state per service had "sent" and "sendWhenFound"
        let json = #"""
        {"id":"7C2D4C56-0B5E-4A43-9E7F-3B1C5E0D9A11","item":{"album":{"_0":{"artists":["A"],"title":"B"}}},
         "knownLinks":[],"origin":{"pageURL":"https://www.byte.fm/"},"addedAt":0,"sent":true,"sendWhenFound":false}
        """#
        let entry = try JSONDecoder().decode(QueueEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.sentTo, [])
        XCTAssertNil(entry.sendTo)
        XCTAssertEqual(entry.destination, .queue)
        XCTAssertEqual(entry.inPlaylist, [])
        XCTAssertEqual(entry.item, .album(AlbumRef(artists: ["A"], title: "B")))
    }
}
