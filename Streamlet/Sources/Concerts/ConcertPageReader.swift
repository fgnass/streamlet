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
        /// The name of the site, for example of the venue
        var siteName: String?
        /// True when the time ran out before the model read the whole page
        var isCut = false
        var pieces = 0
        var cache: ConcertModelReader.Cache = [:]
    }

    /// - Parameter name: the name that the user gave the page, else the name of the site
    static func read(_ url: URL, city: String, name: String? = nil, today: String? = nil,
                     timeLimit: TimeInterval = 300, cache: ConcertModelReader.Cache = [:],
                     progress: ConcertModelReader.Progress? = nil) async throws -> Reading {
        let today = today ?? ConcertStore.today
        let page = try await PageLoader().loadListing(url)
        let source = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "page"
        let siteName = ConcertSource.siteName(declared: page.siteName, title: page.title, city: city)
        let venue = name ?? siteName
        // The page of one venue names its rooms, or itself with a long name: all its concerts
        // are at the venue of the site. The model cannot tell a room from another venue, but
        // the number of places can.
        func concerts(_ entries: [ConcertReading.Entry]) -> [Concert] {
            let keepsVenue = venue != nil && ConcertReading.isOneVenue(entries)
            return ConcertReading.concerts(from: entries, source: source, city: city, venue: venue ?? page.title ?? source,
                                            today: today, link: url, keepsVenue: keepsVenue)
        }
        let structured = ConcertStructuredData.entries(in: page.structuredData, today: today)
        if structured.count >= 3 {
            return Reading(entries: structured, concerts: concerts(structured), method: .structuredData,
                           pageTitle: page.title, siteName: siteName)
        }
        guard ConcertModelReader.isAvailable else { throw ModelMissing() }
        let reading = try await ConcertModelReader.read(page.text, pageTitle: page.title, siteName: siteName,
                                                        today: Concert.date(of: today) ?? Date(), timeLimit: timeLimit,
                                                        cache: cache, progress: progress)
        return Reading(entries: reading.entries, concerts: concerts(reading.entries), method: .languageModel,
                       pageTitle: page.title, siteName: siteName, isCut: reading.isCut, pieces: reading.pieces,
                       cache: reading.cache)
    }
}
