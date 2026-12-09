import XCTest
@testable import StreamletFeeds

final class ConcertReadingTests: XCTestCase {
    private let today = "2026-12-05"

    func testLabelsAreNoTitles() {
        let entries = ["Get Well Soon", "Dagny", "Lee Fields"].map {
            ConcertReading.Entry(date: "2027-01-24", artists: $0, title: "concert")
        } + [ConcertReading.Entry(date: "2027-02-12", artists: "Robine", title: "Feel.Jazz Festival")]
        let names = ConcertReading.concerts(from: entries, source: "x", city: "Hamburg", venue: "X", today: today).map(\.name)
        XCTAssertEqual(names, ["Get Well Soon", "Dagny", "Lee Fields", "Feel.Jazz Festival (mit Robine)"])
    }

    func testValidDays() {
        XCTAssertEqual(ConcertReading.validDay("2026-12-12", today: today), "2026-12-12")
        XCTAssertEqual(ConcertReading.validDay("2026-12-05", today: today), "2026-12-05")
        // A page without years: the model takes this year for a date in January.
        XCTAssertEqual(ConcertReading.validDay("2026-01-20", today: today), "2027-01-20")
        // Some days ago: a past concert, not one in a year
        XCTAssertNil(ConcertReading.validDay("2026-12-01", today: today))
        XCTAssertNil(ConcertReading.validDay("2026-13-01", today: today))
        XCTAssertNil(ConcertReading.validDay("12.12.2026", today: today))
        XCTAssertNil(ConcertReading.validDay("2029-01-01", today: today))
    }

    func testConcerts() {
        let entries = [
            ConcertReading.Entry(date: "2027-01-23", artists: "Get Well Soon"),
            ConcertReading.Entry(date: "2026-12-12", artists: "Hayat.Sounds", kind: "club"),
            ConcertReading.Entry(date: "2027-02-12", artists: "Robine, Salomea", title: "Feel.Jazz Festival", venue: "Hafenklang"),
            ConcertReading.Entry(date: "2027-01-23", artists: "Get Well Soon"),
            ConcertReading.Entry(date: "2027-01-24", artists: " "),
            ConcertReading.Entry(date: "2027-01-25", artists: "„Dagny“", title: "Dagny"),
            ConcertReading.Entry(date: "Fr 22.04.27 [2027-04-22]", artists: "GAIL ANN DORSEY"),
        ]
        let concerts = ConcertReading.concerts(from: entries, source: "mojo", city: "Hamburg", venue: "Mojo Club", today: today)
        XCTAssertEqual(concerts.map(\.name), ["Get Well Soon", "Dagny", "Feel.Jazz Festival (mit Robine, Salomea)", "Gail Ann Dorsey"])
        XCTAssertEqual(concerts.map(\.venue), ["Mojo Club", "Mojo Club", "Hafenklang", "Mojo Club"])
        XCTAssertEqual(concerts.first?.city, "Hamburg")
        // The name in brackets gives the artists, as with Byte FM.
        XCTAssertEqual(concerts[2].artistNameGroups, [["Feel.Jazz Festival"], ["Robine"], ["Salomea"]])
    }
}

final class ConcertDateAnnotationTests: XCTestCase {
    private func annotate(_ text: String) -> String {
        ConcertReading.annotatingDates(in: text, today: "2026-12-05")
    }

    func testForms() {
        XCTAssertEqual(annotate("DAGNY\n30 JAN 27\nconcert"), "DAGNY\n30 JAN 27 [2027-01-30]\nconcert")
        XCTAssertEqual(annotate("Sa 12.12.2026 20:00"), "Sa 12.12.2026 [2026-12-12] 20:00")
        XCTAssertEqual(annotate("Fr 18.12. Einlass 19.30"), "Fr 18.12. [2026-12-18] Einlass 19.30")
        XCTAssertEqual(annotate("Freitag, 5. Februar"), "Freitag, 5. Februar [2027-02-05]")
        XCTAssertEqual(annotate("December 12, 2026 · 8pm"), "December 12, 2026 [2026-12-12] · 8pm")
        XCTAssertEqual(annotate("2027-03-01"), "2027-03-01 [2027-03-01]")
        // Without a year: the next such day. A few days ago stays this year.
        XCTAssertEqual(annotate("10. Januar"), "10. Januar [2027-01-10]")
        XCTAssertEqual(annotate("03.12."), "03.12. [2026-12-03]")
    }

    func testNoDates() {
        XCTAssertEqual(annotate("Einlass 19.30 Uhr, Tickets 25.00 €"), "Einlass 19.30 Uhr, Tickets 25.00 €")
        XCTAssertEqual(annotate("Hungry4 · Ecco2k · 40.12"), "Hungry4 · Ecco2k · 40.12")
        // A time after a day and month is no year.
        XCTAssertEqual(annotate("5. Dezember 20:00"), "5. Dezember [2026-12-05] 20:00")
    }

    func testNamesAsThePageWritesThem() {
        let text = "MUIREANN BRADLEY\n08 MAR 27\nGET WELL SOON\n24 JAN 27"
        let entries = [ConcertReading.Entry(date: "2027-03-08", artists: "Muiraine Bradley"),
                       ConcertReading.Entry(date: "2027-01-24", artists: "Get Well Soon"),
                       ConcertReading.Entry(date: "2027-01-24", artists: "Someone Else")]
        XCTAssertEqual(ConcertReading.aligningNames(entries, with: text).map(\.artists),
                       ["Muireann Bradley", "Get Well Soon", "Someone Else"])
    }
}

final class ConcertPieceTests: XCTestCase {
    func testOnlyLinesNearDates() {
        let text = (["Menu", "Tickets", "Shop", "Newsletter", "Impressum", "Kontakt"]
                    + ["DAGNY", "30 JAN 27 [2027-01-30]", "concert"]
                    + [String(repeating: "A long description. ", count: 20)]
                    + ["Footer", "More", "Links", "Last", "End"]).joined(separator: "\n")
        let lines = ConcertReading.eventLines(of: text)
        XCTAssertEqual(lines.first, "Impressum")
        XCTAssertTrue(lines.contains("DAGNY"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("A long description") })
        XCTAssertEqual(lines.last, "More")
    }

    func testPiecesOverlapAndHaveDates() {
        let lines = (1...30).flatMap { ["Artist \($0)", "\($0) JAN 27 [2027-01-\(String(format: "%02d", $0))]"] }
        let pieces = ConcertReading.pieces(of: lines, limit: 200)
        XCTAssertGreaterThan(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 200 })
        // Each line is in a piece, and the pieces share lines.
        let joined = pieces.joined(separator: "\n")
        XCTAssertTrue(lines.allSatisfy { joined.contains($0) })
        XCTAssertTrue(pieces[1].hasPrefix(lines[pieces[0].split(separator: "\n").count - 3]))
        XCTAssertTrue(ConcertReading.pieces(of: ["Menu", "Shop"], limit: 200).isEmpty)
    }
}

final class ConcertEntryTests: XCTestCase {
    private let mark = String(ConcertReading.groupMark)

    func testEntriesOfTheGroupWithOneDateEach() {
        // Depth 1: the months. Depth 3: the events, the date before the name.
        let text = [
            "Menu", "\(mark)1", "Dezember",
            "\(mark)3", "Sa 12.12. [2026-12-12]", "FRITTENBUDE", "Saal",
            "\(mark)3", "So 13.12. [2026-12-13]", "SOEN", "Saal",
            "\(mark)1", "Januar",
            "\(mark)3", "Sa 23.1. [2027-01-23]", "GET JEALOUS", "Saal",
            "\(mark)3", "Di 26.1. [2027-01-26]", "ELY OAKS",
            "\(mark)5", "Footer link",
        ].joined(separator: "\n")
        XCTAssertEqual(ConcertReading.markingEntries(in: text).split(separator: "\n"), [
            "Menu", "Dezember",
            "---", "Sa 12.12. [2026-12-12]", "FRITTENBUDE", "Saal",
            "---", "So 13.12. [2026-12-13]", "SOEN", "Saal",
            "Januar",
            "---", "Sa 23.1. [2027-01-23]", "GET JEALOUS", "Saal",
            "---", "Di 26.1. [2027-01-26]", "ELY OAKS",
            "Footer link",
        ])
    }

    func testNoEntriesWithoutSuchAGroup() {
        let text = ["\(mark)2", "A [2027-01-01]", "B [2027-01-02]", "\(mark)2", "C", "\(mark)2", "D"].joined(separator: "\n")
        XCTAssertEqual(ConcertReading.markingEntries(in: text), "A [2027-01-01]\nB [2027-01-02]\nC\nD")
    }

    func testPiecesBreakBetweenEntries() {
        let entries = (1...20).map { ["\($0) JAN 27 [2027-01-\(String(format: "%02d", $0))]", "Artist \($0)", "Saal"] }
        let text = (["Menu"] + entries.flatMap { ["---"] + $0 }).joined(separator: "\n")
        let lines = ConcertReading.eventLines(of: text)
        let pieces = ConcertReading.pieces(of: lines, limit: 200)
        XCTAssertGreaterThan(pieces.count, 3)
        for piece in pieces {
            let pieceLines = piece.split(separator: "\n").map(String.init)
            // Whole entries only, and no entry twice
            XCTAssertTrue(pieceLines.first!.hasSuffix("]"), piece)
            XCTAssertEqual(pieceLines.last!, "Saal", piece)
        }
        XCTAssertEqual(pieces.joined(separator: "\n").components(separatedBy: "Artist ").count - 1, 20)
    }
}

final class ConcertNameAlignmentTests: XCTestCase {
    func testPartsOfLines() {
        let text = "J. BERNARDT\nSUPPORT: NOONZY\nGISBERT ZU KNYPHAUSEN | BARKONZERT\nHARBOUR REBELS + CRIM + THE LAW"
        let entries = [ConcertReading.Entry(date: "2026-12-09", artists: "J. Bernhard"),
                       ConcertReading.Entry(date: "2026-12-08", artists: "Gisbert Zu Kniphausen"),
                       ConcertReading.Entry(date: "2026-12-11", artists: "Harbour Rebels, Krim")]
        XCTAssertEqual(ConcertReading.aligningNames(entries, with: text).map(\.artists),
                       ["J. Bernardt", "Gisbert Zu Knyphausen", "Harbour Rebels, CRIM"])
    }
}

final class ConcertVenueTests: XCTestCase {
    func testTheSiteNameForEntriesWithoutVenue() {
        let entries = [ConcertReading.Entry(date: "2027-01-23", artists: "A", venue: "Club X, Room"),
                       ConcertReading.Entry(date: "2027-01-24", artists: "B")]
        let concerts = ConcertReading.concerts(from: entries, source: "x", city: "Hamburg", venue: "Club X",
                                               today: "2026-12-05")
        XCTAssertEqual(concerts.map(\.venue), ["Club X, Room", "Club X"])
        let kept = ConcertReading.concerts(from: entries, source: "x", city: "Hamburg", venue: "Club X",
                                           today: "2026-12-05", keepsVenue: true)
        XCTAssertEqual(kept.map(\.venue), ["Club X", "Club X"])
    }

    func testOneVenue() {
        func entries(_ places: [String]) -> [ConcertReading.Entry] {
            places.map { ConcertReading.Entry(date: "2027-01-23", artists: "A", venue: $0) }
        }
        let rooms = Array(repeating: "Hall", count: 10) + ["Bar", "Bar", "Yard", "Hall, Bar", "Other Club"]
        XCTAssertTrue(ConcertReading.isOneVenue(entries(rooms)))
        let city = (1...12).map { "Club \($0 % 6)" }
        XCTAssertFalse(ConcertReading.isOneVenue(entries(city)))
    }

    func testSiteNames() {
        XCTAssertEqual(ConcertSource.siteName(declared: "Club X Hamburg", title: nil, city: "Hamburg"), "Club X")
        XCTAssertEqual(ConcertSource.siteName(declared: nil, title: "Programm – Club X", city: "Hamburg"), "Club X")
        XCTAssertEqual(ConcertSource.siteName(declared: nil, title: "Club X | Programme", city: "Hamburg"), "Club X")
        XCTAssertEqual(ConcertSource.siteName(declared: nil, title: "Club & Bar", city: "Hamburg"), "Club & Bar")
        XCTAssertNil(ConcertSource.siteName(declared: nil, title: "All the concerts in the Club X in Hamburg", city: "Hamburg"))
        XCTAssertNil(ConcertSource.siteName(declared: "Hamburg", title: nil, city: "Hamburg"))
    }
}

final class ConcertTitleTests: XCTestCase {
    func testEventNames() {
        XCTAssertTrue(ConcertReading.isEventName("Feel.Jazz Festival", artists: "Robine, Salomea"))
        XCTAssertTrue(ConcertReading.isEventName("Groove City Fest", artists: "Peki Momés"))
        XCTAssertFalse(ConcertReading.isEventName("FRITTENBUDE – AUSVERKAUFT", artists: "Frittenbude"))
        XCTAssertFalse(ConcertReading.isEventName("Kind Of Tour", artists: "Blush Always"))
        XCTAssertFalse(ConcertReading.isEventName("Rain & Rust Tour 2027", artists: "Donkey Kid"))
        XCTAssertFalse(ConcertReading.isEventName("Indierock, Alternative | Support: LIIEK", artists: "The Tubs"))
        XCTAssertFalse(ConcertReading.isEventName("Musikexpress & ByteFM präsentieren", artists: "Bernd Begemann"))
        XCTAssertFalse(ConcertReading.isEventName("SO", artists: "Soyuz"))
    }
}
