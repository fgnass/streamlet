import Foundation
import StreamletFeeds
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads the concerts of a listing page with the language model of macOS, on this Mac.
/// For pages without an adapter of their own: the programme of a venue, for example.
enum ConcertModelReader {
    /// What the model read, by the text of each entry of the page (or each piece of a page
    /// without entries). The next reading reads only the entries that are not in it.
    typealias Cache = [String: [ConcertReading.Entry]]

    struct Reading {
        var entries: [ConcertReading.Entry]
        /// True when the time ran out before the model read the whole page
        var isCut: Bool
        /// The pieces of the page that the model read now
        var pieces: Int
        /// What the model read of the entries that the page has now
        var cache: Cache
    }

    /// Done and total pieces of a reading
    typealias Progress = @MainActor @Sendable (Int, Int) -> Void

    static var isAvailable: Bool { PageModelReader.isAvailable }

    static func read(_ text: String, pageTitle: String?, siteName: String?, today: Date = Date(), timeLimit: TimeInterval = 300,
                     cache: Cache = [:], progress: Progress? = nil) async throws -> Reading {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Reading concerts with the language model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return try await Model.read(text, page: Model.pageName(title: pageTitle, siteName: siteName), today: today, deadline: Date().addingTimeInterval(timeLimit),
                                        cache: cache, progress: progress)
        }
        #endif
        return Reading(entries: [], isCut: false, pieces: 0, cache: cache)
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum Model {
    @Generable
    struct Event {
        @Guide(description: "Only the yyyy-MM-dd form from the square brackets after the date of the event")
        var date: String
        @Guide(description: "The names of the performing artists or bands, separated by commas, as the page writes them. Empty when the page names no performer")
        var artists: String
        @Guide(description: "The name of the event when it is not just the names of the performers, for example a festival or a series. Never a genre, a tour name, a description or a word like sold out or canceled. Else empty")
        var title: String
        @Guide(description: "The name of the venue or room when the page names one for this event. Else empty")
        var venue: String
        @Guide(description: "concert: live music by artists or bands. club: a club night, party or DJ set. other: anything else, for example a reading, a talk, a film, comedy or a market. When the page gives the kind of an event, follow it",
               .anyOf(["concert", "club", "other"]))
        var kind: String
    }

    @Generable
    struct Listing {
        @Guide(description: "Every event that the text lists, in the order of the text")
        var events: [Event]
    }

    static func instructions(today: Date, hasEntries: Bool) -> String {
        let day = Concert.dayString(today)
        let weekday = today.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))
        return """
            You read the text of a web page that lists coming events, for example the programme of a venue.
            List each event with its date, its performers and its kind.
            Today is \(weekday), \(day).
            Each date in the text has its exact form in square brackets after it, for example "Fr 4.2. [2027-02-04]". Copy this form for the date of an event, and never change it. Leave out events without such a date.
            Write the performers as the page writes them, without words like "live", "presents", "support:", "tour" or "sold out".
            Ignore navigation, ticket prices, times, descriptions and other text that is not an event.
            """ + (hasEntries ? """

            Lines "---" separate the entries of the page. An event has the date of its own entry, never the date of a neighbouring entry.
            """ : "")
    }

    /// The context of the model holds 4096 tokens. A listing gives an answer of about
    /// 25 tokens per event: a short piece leaves room for the events in it.
    static let chunkLimit = 1800

    static var debug: Bool { ProcessInfo.processInfo.environment["STREAMLET_DUMP"] != nil }

    /// The longest answer for one piece. A model that repeats itself fills the context:
    /// the limit stops it early.
    static let answerLimit = 2000
    /// The longest time for one piece: the model reads about 50 characters a second.
    /// A model that repeats itself takes much longer, even on a short piece.
    static func timeLimit(of piece: String) -> TimeInterval {
        15 + Double(piece.count) * 0.025
    }

    /// A piece for the model, and the entries in it
    private struct Job {
        var text: String
        var units: [String]
    }

    /// The page for the prompt: its title, and the name of its site when the title does not have it
    static func pageName(title: String?, siteName: String?) -> String {
        switch (title, siteName) {
        case let (title?, siteName?) where !title.localizedCaseInsensitiveContains(siteName):
            "the page \"\(title)\" of the site \"\(siteName)\""
        case let (title?, _): "the page \"\(title)\""
        case let (nil, siteName?): "a page of the site \"\(siteName)\""
        case (nil, nil): "a web page"
        }
    }

    static func read(_ text: String, page: String, today: Date, deadline: Date,
                     cache: ConcertModelReader.Cache, progress: ConcertModelReader.Progress?) async throws -> ConcertModelReader.Reading {
        let separator = ConcertReading.entrySeparator
        let text = ConcertReading.markingEntries(in: ConcertReading.annotatingDates(in: text, today: Concert.dayString(today)))
        let lines = ConcertReading.eventLines(of: text)
        let hasEntries = lines.contains(separator)
        // The units of the cache: the entries, or the pieces of a page without entries
        let units = hasEntries
            ? lines.split(separator: separator).map { $0.joined(separator: "\n") }
            : ConcertReading.pieces(of: lines, limit: chunkLimit)
        var known = cache.filter { units.contains($0.key) }
        let todo = units.filter { known[$0] == nil }
        func jobs(of lines: [String], limit: Int, overlap: Int = 3) -> [Job] {
            ConcertReading.pieces(of: lines, limit: limit, overlap: overlap).map {
                Job(text: $0, units: $0.components(separatedBy: "\n\(separator)\n"))
            }
        }
        var queue = hasEntries
            ? jobs(of: Array(todo.map { [$0] }.joined(separator: [separator])), limit: chunkLimit)
            : todo.map { Job(text: $0, units: [$0]) }
        if debug { print("\(lines.count) lines near dates, \(units.count) \(hasEntries ? "entries" : "pieces"), \(todo.count) new, \(queue.count) pieces") }
        var pieces = 0
        var total = queue.count
        func result(isCut: Bool) -> ConcertModelReader.Reading {
            let entries = units.flatMap { known[$0] ?? [] }
            return .init(entries: ConcertReading.aligningNames(entries, with: text), isCut: isCut, pieces: pieces, cache: known)
        }
        while !queue.isEmpty {
            await progress?(total - queue.count, total)
            var job = queue.removeFirst()
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return result(isCut: true) }
            let started = Date()
            if debug { print("piece of \(job.text.count) characters…\n\(job.text)\n…") }
            defer { if debug { print("  \(String(format: "%.1f", Date().timeIntervalSince(started))) s") } }
            do {
                var events: [ConcertReading.Entry]?
                do {
                    events = try await readChunk(job.text, page: page, today: today,
                                                 timeout: min(remaining, timeLimit(of: job.text)))
                } catch LanguageModelSession.GenerationError.unsupportedLanguageOrLocale {
                    // A name in a script the model does not read, Cyrillic for example:
                    // again in Latin letters.
                    if debug { print("  unsupported language: again in Latin letters") }
                    job.text = job.text.applyingTransform(.toLatin, reverse: false) ?? job.text
                    events = try await readChunk(job.text, page: page, today: today,
                                                 timeout: min(deadline.timeIntervalSinceNow, timeLimit(of: job.text)))
                }
                if let events {
                    if hasEntries {
                        for (unit, found) in zip(job.units, ConcertReading.assign(events, to: job.units)) {
                            known[unit] = found
                        }
                    } else {
                        known[job.units[0], default: []] += events
                    }
                    pieces += 1
                    if debug { print("  \(events.count) events") }
                    continue
                }
                if debug { print("  time out") }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if debug { print("  error: \(error)") }
            }
            // Too long, too slow or refused: the two halves, else without this piece.
            let pieceLines = job.text.split(separator: "\n").map(String.init)
            let halves = pieceLines.count >= 6 ? jobs(of: pieceLines, limit: job.text.count / 2 + 1, overlap: 2) : []
            if halves.count > 1 {
                queue.insert(contentsOf: hasEntries ? halves : halves.map { Job(text: $0.text, units: job.units) }, at: 0)
                total += halves.count
            } else {
                // Not again at the next reading: the model cannot read it.
                for unit in job.units where known[unit] == nil { known[unit] = [] }
            }
        }
        return result(isCut: false)
    }

    private static func readChunk(_ chunk: String, page: String, today: Date, timeout: TimeInterval) async throws -> [ConcertReading.Entry]? {
        // A sentence first: a listing of names and dates alone has no language that the
        // model can tell, and the model then refuses it as an unsupported language.
        let prompt = "Read the events in this part of the programme on \(page):\n\n" + chunk
        return try await withThrowingTaskGroup(of: [ConcertReading.Entry]?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions(today: today, hasEntries: chunk.contains("\n\(ConcertReading.entrySeparator)\n")))
                let response = try await session.respond(to: prompt, generating: Listing.self,
                                                         options: GenerationOptions(sampling: .greedy, maximumResponseTokens: answerLimit))
                return response.content.events.map {
                    ConcertReading.Entry(date: $0.date, artists: $0.artists, title: $0.title, venue: $0.venue, kind: $0.kind)
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }
}
#endif

#if DEBUG
extension ConcertModelReader {
    /// `--read-concerts-ai <url> [city]`: reads the concerts of a page with the language
    /// model, prints them and quits.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--read-concerts-ai"), index + 1 < args.count,
              let url = URL(string: args[index + 1]) else { return }
        let city = index + 2 < args.count ? args[index + 2] : "?"
        Task { @MainActor in
            let start = Date()
            do {
                // STREAMLET_CONCERT_CACHE: a file for what the model read, to try the cache.
                let cacheFile = ProcessInfo.processInfo.environment["STREAMLET_CONCERT_CACHE"].map { URL(fileURLWithPath: $0) }
                let cache = cacheFile.flatMap { try? Data(contentsOf: $0) }
                    .flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? [:]
                let reading = try await ConcertPageReader.read(url, city: city, cache: cache)
                if let cacheFile, let data = try? JSONEncoder().encode(reading.cache) { try? data.write(to: cacheFile) }
                print("Title: \(reading.pageTitle ?? "-"), site: \(reading.siteName ?? "-")")
                print("Method: \(reading.method.rawValue)")
                for entry in reading.entries {
                    print("  [\(entry.kind)] \(entry.date)  \(entry.artists)\(entry.title.isEmpty ? "" : " | \(entry.title)")\(entry.venue.isEmpty ? "" : " @ \(entry.venue)")")
                }
                print("\(reading.entries.count) events, \(reading.concerts.count) concerts, \(reading.pieces) pieces\(reading.isCut ? ", cut" : "") in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
            } catch {
                print("Error: \(error.localizedDescription)")
            }
            exit(0)
        }
    }
}
#endif
