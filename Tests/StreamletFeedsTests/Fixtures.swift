import Foundation
import XCTest
@testable import StreamletFeeds

/// Fixtures are saved data from the real pages and APIs, so the tests run without network.
enum Fixture {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func page(_ name: String) throws -> PageData {
        try XCTUnwrap(PageData.decode(data(name)), "Fixture \(name) does not decode")
    }
}

extension Candidate {
    /// The readings of a track candidate, or an empty list for an album.
    var readings: [TrackRef] {
        if case .track(let readings) = item { return readings }
        return []
    }

    var album: AlbumRef? {
        if case .album(let album) = item { return album }
        return nil
    }
}
