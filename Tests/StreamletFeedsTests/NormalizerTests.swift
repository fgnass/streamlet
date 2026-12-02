import XCTest
@testable import StreamletFeeds

final class NormalizerTests: XCTestCase {
    func testKeyRemovesDiacriticsPunctuationAndLeadingThe() {
        XCTAssertEqual(Normalizer.key("Beyoncé & The Band!"), "beyonce and the band")
        XCTAssertEqual(Normalizer.key("The Beatles"), "beatles")
        XCTAssertEqual(Normalizer.key("The"), "the")
        XCTAssertEqual(Normalizer.key("You Can You Can’t"), Normalizer.key("You Can You Can't"))
        XCTAssertEqual(Normalizer.key("La Sécurité"), "la securite")
        XCTAssertEqual(Normalizer.key("Straße"), "strasse")
        XCTAssertEqual(Normalizer.key("People, I Hope You Know The World Is Ending."), "people i hope you know the world is ending")
    }

    func testSplitArtists() {
        XCTAssertEqual(Normalizer.splitArtists("Kali Uchis und Helado Negro"), ["Kali Uchis", "Helado Negro"])
        XCTAssertEqual(Normalizer.splitArtists("Monkey Safari,\u{a0}DJ Island"), ["Monkey Safari", "DJ Island"])
        XCTAssertEqual(Normalizer.splitArtists("Monkey Safari & DJ Island"), ["Monkey Safari", "DJ Island"])
        XCTAssertEqual(Normalizer.splitArtists("Hot Chip feat. Beth Ditto"), ["Hot Chip", "Beth Ditto"])
        XCTAssertEqual(Normalizer.splitArtists("Lee „Scratch“ Perry, Mouse On Mars"), ["Lee „Scratch“ Perry", "Mouse On Mars"])
        XCTAssertEqual(Normalizer.splitArtists("Jazz-N-Groove"), ["Jazz-N-Groove"])
    }

    func testSplitTitleKeepsRemixAsVersion() {
        XCTAssertEqual(Normalizer.splitTitle("La La Tune - A-Trak Remix"),
                       .init(title: "La La Tune", version: "A-Trak Remix", featured: []))
        XCTAssertEqual(Normalizer.splitTitle("La La Tune (A-Trak Remix)"),
                       .init(title: "La La Tune", version: "A-Trak Remix", featured: []))
        XCTAssertEqual(Normalizer.splitTitle("Edge of Desire (Jazz-N-Groove Extended Club Mix)"),
                       .init(title: "Edge of Desire", version: "Jazz-N-Groove Extended Club Mix", featured: []))
    }

    func testSplitTitleTakesFeaturingAndLabel() {
        XCTAssertEqual(Normalizer.splitTitle("Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)"),
                       .init(title: "Get Lucky", version: "Radio Edit", featured: ["Pharrell Williams", "Nile Rodgers"]))
        XCTAssertEqual(Normalizer.splitTitle("Numbers (feat. Roddy Ricch)"),
                       .init(title: "Numbers", version: nil, featured: ["Roddy Ricch"]))
        XCTAssertEqual(Normalizer.splitTitle("Track ft. Someone"),
                       .init(title: "Track", version: nil, featured: ["Someone"]))
        XCTAssertEqual(Normalizer.splitTitle("Age Of Capricorn [Warp]"),
                       .init(title: "Age Of Capricorn", version: nil, featured: []))
        XCTAssertEqual(Normalizer.splitTitle("Song (Live) [Warp]"),
                       .init(title: "Song", version: "Live", featured: []))
    }

    func testSplitTitleKeepsOtherBrackets() {
        XCTAssertEqual(Normalizer.splitTitle("(I Can't Get No) Satisfaction").title, "(I Can't Get No) Satisfaction")
        XCTAssertEqual(Normalizer.splitTitle("Song (Part 2)").title, "Song (Part 2)")
        XCTAssertEqual(Normalizer.splitTitle("How Long Have You Been Away?").title, "How Long Have You Been Away?")
        // A dash without a version word is part of the title
        XCTAssertEqual(Normalizer.splitTitle("Tom - Sawyer").title, "Tom - Sawyer")
    }

    func testVersionSignatureIgnoresSoftWords() {
        XCTAssertEqual(Normalizer.versionSignature("Extended Mix"), [])
        XCTAssertEqual(Normalizer.versionSignature("Original Mix"), [])
        XCTAssertEqual(Normalizer.versionSignature("Radio Edit"), [])
        XCTAssertEqual(Normalizer.versionSignature("2011 Remastered Version"), [])
        XCTAssertEqual(Normalizer.versionSignature("A-Trak Remix Extended Version"), ["a", "trak", "remix"])
        XCTAssertEqual(Normalizer.versionSignature("Live"), ["live"])
    }

    func testSimilarity() {
        XCTAssertEqual(Normalizer.similarity("abc", "abc"), 1)
        XCTAssertGreaterThan(Normalizer.similarity("ali amelie", "ali amelia"), 0.85)
        XCTAssertLessThan(Normalizer.similarity("haus geek", "lofi cassette"), 0.5)
    }
}
