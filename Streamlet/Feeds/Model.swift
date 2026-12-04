import Foundation

/// A streaming service that Streamlet can find tracks in, or that a page links to.
public enum ServiceID: String, Codable, CaseIterable, Hashable {
    case deezer
    case youtubeMusic
    case spotify
    /// youtube.com itself: it finds tracks with the search of YouTube Music, whose videos also play there.
    case youtube

    public var name: String {
        switch self {
        case .deezer: return "Deezer"
        case .youtubeMusic: return "YouTube Music"
        case .spotify: return "Spotify"
        case .youtube: return "YouTube"
        }
    }

    /// The service whose web player runs on this host, if any.
    public static func forHost(_ host: String) -> ServiceID? {
        let host = host.lowercased()
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if matches("music.youtube.com") { return .youtubeMusic }
        if matches("deezer.com") { return .deezer }
        if matches("spotify.com") { return .spotify }
        if matches("youtube.com") { return .youtube }
        return nil
    }
}

public struct ServiceLink: Codable, Hashable {
    public var service: ServiceID
    public var url: URL

    public init(service: ServiceID, url: URL) {
        self.service = service
        self.url = url
    }
}

/// What a page tells about a song, independent of any service.
public struct TrackRef: Codable, Hashable {
    /// Empty when the page does not name the artist clearly. Then `context` must
    /// contain the artist of a search result.
    public var artists: [String]
    /// The title without the version.
    public var title: String
    /// For example "A-Trak Remix" or "Extended Mix".
    public var version: String?
    /// Text around the track on the page, for example a teaser.
    public var context: String?

    public init(artists: [String], title: String, version: String? = nil, context: String? = nil) {
        self.artists = artists
        self.title = title
        self.version = version
        self.context = context
    }

    /// "Artist – Title (Version)", for lists and logs.
    public var displayName: String {
        var name = title
        if let version, !version.isEmpty { name += " (\(version))" }
        return artists.isEmpty ? name : artists.joined(separator: ", ") + " – " + name
    }
}

public struct AlbumRef: Codable, Hashable {
    public var artists: [String]
    public var title: String

    public init(artists: [String], title: String) {
        self.artists = artists
        self.title = title
    }

    public var displayName: String {
        artists.isEmpty ? title : artists.joined(separator: ", ") + " – " + title
    }
}

/// One thing to play. A track can have several readings when the page does not
/// make clear which part is the artist and which is the title. The resolver tries
/// them in order.
public enum QueueItem: Codable, Hashable {
    case track([TrackRef])
    case album(AlbumRef)

    public var displayName: String {
        switch self {
        case .track(let readings): return readings.first?.displayName ?? ""
        case .album(let album): return album.displayName
        }
    }
}

/// The page that an entry comes from.
public struct Origin: Codable, Hashable {
    public var pageURL: URL
    public var pageTitle: String?
    /// The start of the track in a video, for example a DJ set.
    public var offset: TimeInterval?

    public init(pageURL: URL, pageTitle: String? = nil, offset: TimeInterval? = nil) {
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.offset = offset
    }
}

/// An item that a page gives, before it goes into the queue.
public struct Candidate: Codable, Hashable {
    public var item: QueueItem
    public var knownLinks: [ServiceLink]
    public var offset: TimeInterval?

    public init(item: QueueItem, knownLinks: [ServiceLink] = [], offset: TimeInterval? = nil) {
        self.item = item
        self.knownLinks = knownLinks
        self.offset = offset
    }
}

/// Where an entry goes in a service: the queue of its web player, or the "Streamlet"
/// playlist in the user's account
public enum Destination: String, Codable, Hashable {
    case queue, playlist
}

public struct QueueEntry: Codable, Hashable, Identifiable {
    public var id: UUID
    public var item: QueueItem
    public var knownLinks: [ServiceLink]
    public var origin: Origin
    public var addedAt: Date
    /// The services whose queue has the entry.
    public var sentTo: Set<ServiceID>
    /// The services whose "Streamlet" playlist has the entry.
    public var inPlaylist: Set<ServiceID>
    /// The service that gets the entry as soon as it is found there, and where it goes.
    public var sendTo: ServiceID?
    public var destination: Destination

    public init(id: UUID = UUID(), item: QueueItem, knownLinks: [ServiceLink] = [], origin: Origin,
                addedAt: Date = Date(), sentTo: Set<ServiceID> = [], inPlaylist: Set<ServiceID> = [],
                sendTo: ServiceID? = nil, destination: Destination = .queue) {
        self.id = id
        self.item = item
        self.knownLinks = knownLinks
        self.origin = origin
        self.addedAt = addedAt
        self.sentTo = sentTo
        self.inPlaylist = inPlaylist
        self.sendTo = sendTo
        self.destination = destination
    }

    /// The entry is in the queue or the playlist of the service.
    public func isDone(_ destination: Destination, in service: ServiceID) -> Bool {
        destination == .queue ? sentTo.contains(service) : inPlaylist.contains(service)
    }

    private enum CodingKeys: String, CodingKey {
        case id, item, knownLinks, origin, addedAt, sentTo, inPlaylist, sendTo, destination
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        item = try container.decode(QueueItem.self, forKey: .item)
        knownLinks = try container.decodeIfPresent([ServiceLink].self, forKey: .knownLinks) ?? []
        origin = try container.decode(Origin.self, forKey: .origin)
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        sentTo = try container.decodeIfPresent(Set<ServiceID>.self, forKey: .sentTo) ?? []
        inPlaylist = try container.decodeIfPresent(Set<ServiceID>.self, forKey: .inPlaylist) ?? []
        sendTo = try container.decodeIfPresent(ServiceID.self, forKey: .sendTo)
        destination = try container.decodeIfPresent(Destination.self, forKey: .destination) ?? .queue
    }
}
