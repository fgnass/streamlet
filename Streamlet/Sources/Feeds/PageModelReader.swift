import Foundation
import StreamletFeeds
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads the songs and albums of a page with the language model of macOS (Apple
/// Intelligence), on this Mac. Much slower than the rules of `GenericReader`, but it
/// understands sentences, and it tells albums from tracks.
enum PageModelReader {
    struct Reading {
        var candidates: [Candidate]
        /// True when the time ran out before the model read the whole page
        var isCut: Bool
    }

    /// The model gets this long for a page. A blog page of 20 posts took about 35 seconds on
    /// an M1, more when the Mac is busy.
    static let timeLimit: TimeInterval = 90

    /// True when this Mac has the model and it is ready.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// The songs and albums in the text, in page order.
    static func read(_ text: String, pageTitle: String?) async throws -> Reading {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            // The user waits for it: no App Nap while the model reads.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Reading a page with the language model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return try await Model.read(text, pageTitle: pageTitle, deadline: Date().addingTimeInterval(timeLimit))
        }
        #endif
        return Reading(candidates: [], isCut: false)
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum Model {
    @Generable
    struct MusicItem {
        @Guide(description: "All artists of the item, separated by commas, as the page names them")
        var artist: String
        @Guide(description: "The title of the song or album, without quotes")
        var title: String
        @Guide(description: "album when the page presents a whole album, EP or LP, else track", .anyOf(["track", "album"]))
        var kind: String
    }

    @Generable
    struct PageMusic {
        @Guide(description: "Every song or album that the page presents, in page order")
        var items: [MusicItem]
    }

    static let instructions = """
        You read the text of a web page about music and list the songs and albums it presents.
        Only list music that the page itself presents or recommends: posts, playlists, track lists, reviews.
        Ignore navigation, dates, names of shows or episodes, record labels, comments and other text.
        Each item needs an artist and a title. Skip an item when the page does not name its artist.
        """

    /// The context of the model holds 4096 tokens: instructions, the piece of the page and
    /// the answer. About 3.3 characters make a token in the pages tested, so a piece of 6500
    /// characters (about 2000 tokens) leaves room for an answer of about 40 items. Each
    /// piece costs time of its own: most blog pages should fit into one.
    static let chunkLimit = 6500

    static func read(_ text: String, pageTitle: String?, deadline: Date) async throws -> PageModelReader.Reading {
        var found: [Candidate] = []
        for chunk in ModelReading.chunks(of: text, limit: chunkLimit) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, let items = try await readChunk(chunk, pageTitle: pageTitle, timeout: remaining) else {
                return .init(candidates: GenericReader.merge(found), isCut: true)
            }
            found += items
        }
        return .init(candidates: GenericReader.merge(found), isCut: false)
    }

    /// One piece of the page, or nil when the time runs out first. (`streamResponse` would
    /// give the items one by one, but it was many times slower than `respond`.)
    private static func readChunk(_ chunk: String, pageTitle: String?, timeout: TimeInterval) async throws -> [Candidate]? {
        let prompt = (pageTitle.map { "Page title: \($0)\n\n" } ?? "") + "Page text:\n\n" + chunk
        return try await withThrowingTaskGroup(of: [Candidate]?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, generating: PageMusic.self,
                                                         options: GenerationOptions(sampling: .greedy))
                return response.content.items.compactMap(candidate)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private static func candidate(_ item: MusicItem) -> Candidate? {
        ModelReading.candidate(artist: item.artist, title: item.title, isAlbum: item.kind == "album")
    }
}
#endif
