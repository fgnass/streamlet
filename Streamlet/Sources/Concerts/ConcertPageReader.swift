import Foundation
import StreamletFeeds

/// Reads the concerts of any listing page: from its schema.org data when it has some,
/// else with the language model of this Mac.
@MainActor
enum ConcertPageReader {
    enum Method: String {
        case structuredData = "schema.org data"
        case languageModel = "language model"
    }

    struct Reading {
        var entries: [ConcertReading.Entry]
        var concerts: [Concert]
        var method: Method
        var pageTitle: String?
        /// True when the time ran out before the model read the whole page
        var isCut = false
        var pieces = 0
    }

    static func read(_ url: URL, city: String, venue: String? = nil, today: String? = nil,
                     timeLimit: TimeInterval = 300) async throws -> Reading {
        let today = today ?? ConcertStore.today
        let page = try await PageLoader().loadListing(url)
        let source = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "page"
        let venue = venue ?? page.title ?? source
        func concerts(_ entries: [ConcertReading.Entry]) -> [Concert] {
            ConcertReading.concerts(from: entries, source: source, city: city, venue: venue, today: today, link: url)
        }
        let structured = ConcertStructuredData.entries(in: page.structuredData, today: today)
        if structured.count >= 3 {
            return Reading(entries: structured, concerts: concerts(structured), method: .structuredData, pageTitle: page.title)
        }
        let reading = try await ConcertModelReader.read(page.text, pageTitle: page.title,
                                                        today: Concert.date(of: today) ?? Date(), timeLimit: timeLimit)
        return Reading(entries: reading.entries, concerts: concerts(reading.entries), method: .languageModel,
                       pageTitle: page.title, isCut: reading.isCut, pieces: reading.pieces)
    }
}
