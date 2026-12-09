import XCTest
@testable import StreamletFeeds

final class ConcertStructuredDataTests: XCTestCase {
    private let today = "2026-12-05"

    func testEvents() {
        let blocks = [
            #"{"@context":"https:\/\/schema.org","@type":"Event","name":"Death Angel &amp; Guests","startDate":"2026-12-13T18:30:00+01:00","location":{"@type":"Place","name":"FABRIK"}}"#,
            #"{"@context":"https://schema.org","@graph":[{"@type":"WebPage"},{"@type":"MusicEvent","name":"Feel.Jazz Festival","startDate":"2027-02-12","performer":[{"@type":"MusicGroup","name":"Robine"},{"@type":"Person","name":"Salomea"}]}]}"#,
            #"[{"@type":"ComedyEvent","name":"Stand-up","startDate":"2026-12-20T20:00"},{"@type":"MusicEvent","name":"Old","startDate":"2026-11-01"},{"@type":"MusicEvent","name":"Off","startDate":"2027-01-01","eventStatus":"https://schema.org/EventCancelled"}]"#,
            "not json",
        ]
        let entries = ConcertStructuredData.entries(in: blocks, today: today)
        XCTAssertEqual(entries, [
            ConcertReading.Entry(date: "2026-12-13", artists: "Death Angel & Guests", venue: "FABRIK"),
            ConcertReading.Entry(date: "2027-02-12", artists: "Robine, Salomea", title: "Feel.Jazz Festival"),
            ConcertReading.Entry(date: "2026-12-20", artists: "Stand-up", kind: "other"),
        ])
    }

    func testItemList() {
        let block = #"{"@type":"ItemList","itemListElement":[{"@type":"ListItem","item":{"@type":"MusicEvent","name":"A","startDate":"2027-01-01"}},{"@type":"ListItem","item":{"@type":"MusicEvent","name":"B","startDate":"2027-01-02"}}]}"#
        XCTAssertEqual(ConcertStructuredData.entries(in: [block], today: today).map(\.artists), ["A", "B"])
    }
}
