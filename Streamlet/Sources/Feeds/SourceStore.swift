import AppKit
import Foundation
import StreamletFeeds

/// The pages that the user reads for new music. They are read again when the import
/// window opens and their last reading is old, one after the other, never in the background.
/// Sources and their icons are saved in Application Support.
@MainActor
final class SourceStore: ObservableObject {
    static let shared = SourceStore()

    @Published private(set) var sources: [Source] = []
    /// The source that is read now
    @Published private(set) var loadingID: UUID?
    /// The last problem per source, until it is read again
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var icons: [String: NSImage] = [:]

    /// A reading counts this long. Then the source is read again when the window opens.
    static let maxAge: TimeInterval = 30 * 60

    private let directory: URL
    private let loader = PageLoader()
    private var refreshTask: Task<Void, Never>?
    private var queued: [UUID] = []
    private var iconRequests = Set<String>()

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streamlet", isDirectory: true)
        if let data = try? Data(contentsOf: self.directory.appendingPathComponent("sources.json")),
           let saved = try? JSONDecoder().decode([Source].self, from: data) {
            sources = saved
        }
    }

    func source(_ id: UUID) -> Source? {
        sources.first { $0.id == id }
    }

    func contains(_ url: URL) -> Bool {
        sources.contains { Source.samePage($0.url, url) }
    }

    var newCount: Int {
        sources.reduce(0) { $0 + $1.newItems.count }
    }

    // MARK: Changes

    /// Adds a page. With a reading from the preview, it is not read again.
    @discardableResult
    func add(_ url: URL, title: String?, items: [Candidate]? = nil) -> UUID {
        if let existing = sources.first(where: { Source.samePage($0.url, url) }) { return existing.id }
        var source = Source(url: url, title: title.flatMap { Source.shortTitle($0, url: url) })
        if let items { source.update(items: items, title: title, at: Date()) }
        sources.append(source)
        save()
        loadIcon(for: url)
        if items == nil { refresh(source.id) }
        return source.id
    }

    func remove(_ id: UUID) {
        sources.removeAll { $0.id == id }
        queued.removeAll { $0 == id }
        errors[id] = nil
        save()
    }

    func markSeen(_ items: [QueueItem], in id: UUID) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let before = sources[index].seen
        sources[index].markSeen(items)
        if sources[index].seen != before { save() }
    }

    func markAllSeen() {
        for index in sources.indices { sources[index].markSeen(sources[index].items.map(\.item)) }
        save()
    }

    // MARK: Reading

    /// Reads the sources whose last reading is old.
    func refreshStale(now: Date = Date()) {
        for source in sources where source.loadedAt.map({ now.timeIntervalSince($0) > Self.maxAge }) ?? true {
            refresh(source.id)
        }
        sources.forEach { loadIcon(for: $0.url) }
    }

    func refreshAll() {
        sources.forEach { refresh($0.id) }
    }

    func refresh(_ id: UUID) {
        guard !queued.contains(id), loadingID != id else { return }
        queued.append(id)
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while let self, !self.queued.isEmpty {
                let id = self.queued.removeFirst()
                guard let source = self.source(id) else { continue }
                self.loadingID = id
                do {
                    let result = try await self.loader.load(source.url)
                    if let index = self.sources.firstIndex(where: { $0.id == id }) {
                        self.sources[index].update(items: result.candidates, title: result.pageTitle, at: Date())
                        self.errors[id] = nil
                        self.save()
                    }
                } catch is CancellationError {
                } catch {
                    self.errors[id] = error.localizedDescription
                }
                self.loadingID = nil
            }
            self?.refreshTask = nil
        }
    }

    // MARK: Icons

    func icon(for url: URL) -> NSImage? {
        url.host.flatMap { icons[Self.iconKey($0)] }
    }

    private static func iconKey(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var iconDirectory: URL { directory.appendingPathComponent("SourceIcons", isDirectory: true) }

    /// The icon from the disk at once; from the site when there is none yet.
    func loadIcon(for url: URL) {
        guard let host = url.host else { return }
        let key = Self.iconKey(host)
        guard icons[key] == nil, iconRequests.insert(key).inserted else { return }
        let file = iconDirectory.appendingPathComponent(key)
        if let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
            icons[key] = image
            return
        }
        guard let site = URL(string: "https://\(host)/") else { return }
        Task { [weak self] in
            guard let data = await ServiceSuggestionsManager.fetchFavicon(url: site, name: key),
                  data.count < 2_000_000, let image = NSImage(data: data), let self else { return }
            self.icons[key] = image
            try? FileManager.default.createDirectory(at: self.iconDirectory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: Files

    private func save() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(sources).write(to: directory.appendingPathComponent("sources.json"), options: .atomic)
        } catch {
            print("Streamlet: cannot save sources: \(error.localizedDescription)")
        }
    }
}
