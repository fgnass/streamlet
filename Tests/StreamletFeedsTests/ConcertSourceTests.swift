import XCTest
@testable import StreamletFeeds

final class ConcertSourceTests: XCTestCase {
    func testPageURL() {
        XCTAssertEqual(ConcertSource.pageURL(from: " knusthamburg.de/programm/ ")?.absoluteString, "https://knusthamburg.de/programm/")
        XCTAssertEqual(ConcertSource.pageURL(from: "http://example.com")?.absoluteString, "http://example.com")
        XCTAssertNil(ConcertSource.pageURL(from: "knust hamburg"))
        XCTAssertNil(ConcertSource.pageURL(from: "knust"))
        XCTAssertEqual(ConcertSource(url: URL(string: "https://www.mojo.de/programme/")!, name: "Mojo", city: "Hamburg").host, "mojo.de")
    }

    func testMerge() {
        let byteFM = [
            Concert(id: "b1", name: "Get Well Soon", day: "2027-01-24", city: "Hamburg", venue: "Knust"),
            Concert(id: "b2", name: "Groove City Fest (mit Peki Momés, Guess What u. a.)", day: "2027-04-03", city: "Hamburg", venue: ""),
        ]
        let page = [
            Concert(id: "p1", name: "Get Well Soon", day: "2027-01-24", city: "hamburg", venue: "Saal"),
            Concert(id: "p2", name: "Peki Momés", day: "2027-04-03", city: "Hamburg", venue: "Knust"),
            Concert(id: "p3", name: "Get Well Soon", day: "2027-01-25", city: "Hamburg", venue: "Saal"),
            Concert(id: "p4", name: "Dagny", day: "2027-01-24", city: "Hamburg", venue: "Saal"),
        ]
        let merged = ConcertMerge.merged([byteFM, page])
        XCTAssertEqual(merged.map(\.id), ["b1", "p4", "p3", "b2"])
        XCTAssertEqual(merged.last?.venue, "Knust")
    }

    func testAssign() {
        let entries = ["Sa 12.12. [2026-12-12]\nFRITTENBUDE\nSaal",
                       "Sa 12.12. [2026-12-12]\nJUST TAYLOR BIRTHDAY SPECIAL\nTurmzimmer",
                       "So 13.12. [2026-12-13]\nSOEN"]
        let events = [ConcertReading.Entry(date: "2026-12-12", artists: "Just Taylor", kind: "club"),
                      ConcertReading.Entry(date: "2026-12-13", artists: "Soen"),
                      ConcertReading.Entry(date: "2026-12-12", artists: "Frittenbude")]
        XCTAssertEqual(ConcertReading.assign(events, to: entries).map { $0.map(\.artists) },
                       [["Frittenbude"], ["Just Taylor"], ["Soen"]])
    }
}

final class ConcertMergeNameTests: XCTestCase {
    func testLongerName() {
        let merged = ConcertMerge.merged([
            [Concert(id: "b", name: "Erdmöbel", day: "2026-12-17", city: "Hamburg", venue: "Fabrik")],
            [Concert(id: "f", name: "Erdmöbel Weihnachtstour 2026", day: "2026-12-17", city: "Hamburg", venue: "Fabrik"),
             Concert(id: "x", name: "Erdbeben", day: "2026-12-17", city: "Hamburg", venue: "Fabrik")],
        ])
        XCTAssertEqual(merged.map(\.id), ["b", "x"])
    }
}
