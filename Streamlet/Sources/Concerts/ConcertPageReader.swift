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

    struct ModelMissing: LocalizedError {
        var errorDescription: String? {
            "This page has no concert data that Streamlet can read without Apple Intelligence."
        }
    }

    struct Reading {
        var entries: [ConcertReading.Entry]
        var concerts: [Concert]
        var method: Method
        var pageTitle: String?
        /// True when the time ran out before the model read the whole page
        var isCut = false
        var pieces = 0
        var cache: ConcertModelReader.Cache = [:]
    }

    static func read(_ url: URL, city: String, venue: String? = nil, today: String? = nil,
                     timeLimit: TimeInterval = 300, cache: ConcertModelReader.Cache = [:],
                     progress: ConcertModelReader.Progress? = nil) async throws -> Reading {
        let today = today ?? ConcertStore.today
        let page = try await PageLoader().loadListing(url)
        let source = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "page"
        // A venue page names its rooms, or the venue in a long form: the name that the user gave stays.
        let keepsVenue = venue != nil
        let venue = venue ?? page.title ?? source
        func concerts(_ entries: [ConcertReading.Entry]) -> [Concert] {
            ConcertReading.concerts(from: entries, source: source, city: city, venue: venue, today: today, link: url,
                                     keepsVenue: keepsVenue)
        }
        let structured = ConcertStructuredData.entries(in: page.structuredData, today: today)
        if structured.count >= 3 {
            return Reading(entries: structured, concerts: concerts(structured), method: .structuredData, pageTitle: page.title)
        }
        guard ConcertModelReader.isAvailable else { throw ModelMissing() }
        let reading = try await ConcertModelReader.read(page.text, pageTitle: page.title,
                                                        today: Concert.date(of: today) ?? Date(), timeLimit: timeLimit,
                                                        cache: cache, progress: progress)
        return Reading(entries: reading.entries, concerts: concerts(reading.entries), method: .languageModel,
                       pageTitle: page.title, isCut: reading.isCut, pieces: reading.pieces, cache: reading.cache)
    }
}
