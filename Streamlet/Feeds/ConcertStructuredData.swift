import Foundation

/// Reads the events that a page describes with schema.org data (JSON-LD). Many venue sites
/// have it for search engines: exact dates without a language model.
public enum ConcertStructuredData {
    /// Types of schema.org events that are no concerts
    static let otherTypes: Set<String> = [
        "BusinessEvent", "ChildrensEvent", "ComedyEvent", "CourseInstance", "EducationEvent",
        "ExhibitionEvent", "FoodEvent", "Hackathon", "LiteraryEvent", "SaleEvent", "ScreeningEvent",
        "SportsEvent", "TheaterEvent", "VisualArtsEvent",
    ]
    static let clubTypes: Set<String> = ["DanceEvent", "SocialEvent"]
    static let concertTypes: Set<String> = ["Event", "MusicEvent", "Festival", "PublicationEvent"]

    /// The events in the JSON-LD blocks of a page, from today on. Cancelled events are left out.
    /// - Parameter today: "yyyy-MM-dd"
    public static func entries(in blocks: [String], today: String) -> [ConcertReading.Entry] {
        var events: [[String: Any]] = []
        for block in blocks {
            guard let data = block.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            else { continue }
            collect(json, into: &events)
        }
        return events.compactMap { entry(of: $0, today: today) }
    }

    /// The number of events in the blocks: a page with a few is no listing.
    public static func hasListing(in blocks: [String], today: String) -> Bool {
        entries(in: blocks, today: today).count >= 3
    }

    private static func types(of node: [String: Any]) -> [String] {
        let type = node["@type"]
        let names = (type as? [String]) ?? [(type as? String)].compactMap { $0 }
        return names.map { $0.replacingOccurrences(of: "http://schema.org/", with: "")
            .replacingOccurrences(of: "https://schema.org/", with: "") }
    }

    private static func isEvent(_ node: [String: Any]) -> Bool {
        types(of: node).contains { $0.hasSuffix("Event") || $0 == "Festival" || $0 == "CourseInstance" }
    }

    private static func collect(_ json: Any, into events: inout [[String: Any]]) {
        if let list = json as? [Any] {
            for item in list { collect(item, into: &events) }
        } else if let node = json as? [String: Any] {
            if isEvent(node), node["startDate"] != nil {
                events.append(node)
                return
            }
            for key in ["@graph", "itemListElement", "item", "subEvent", "event", "events", "mainEntity"] {
                if let child = node[key] { collect(child, into: &events) }
            }
        }
    }

    private static func entry(of node: [String: Any], today: String) -> ConcertReading.Entry? {
        guard let start = node["startDate"] as? String, let day = ConcertReading.isoDay(in: start),
              day >= today, Concert.date(of: day) != nil else { return nil }
        if let status = node["eventStatus"] as? String, status.contains("Cancelled") { return nil }
        let name = text(node["name"])
        let performers = names(node["performer"])
        let venue = names(node["location"]).first ?? ""
        let types = types(of: node)
        let kind: String
        if types.contains(where: otherTypes.contains) {
            kind = "other"
        } else if types.contains(where: clubTypes.contains) {
            kind = "club"
        } else {
            kind = "concert"
        }
        let artists = performers.isEmpty ? name : performers.joined(separator: ", ")
        let title = performers.isEmpty ? "" : name
        guard !artists.isEmpty else { return nil }
        return ConcertReading.Entry(date: day, artists: artists, title: title, venue: venue, kind: kind)
    }

    /// The names of a person, place or organization, or of a list of them
    private static func names(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.flatMap { names($0) } }
        if let node = value as? [String: Any] { return [text(node["name"])].filter { !$0.isEmpty } }
        return [text(value)].filter { !$0.isEmpty }
    }

    /// Plain text: sites often put HTML entities and tags into their data.
    static func text(_ value: Any?) -> String {
        guard var text = value as? String else { return "" }
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let entities = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&#039;": "'", "&apos;": "'",
                        "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&ndash;": "–", "&#8211;": "–", "&mdash;": "—"]
        for (entity, character) in entities { text = text.replacingOccurrences(of: entity, with: character) }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
