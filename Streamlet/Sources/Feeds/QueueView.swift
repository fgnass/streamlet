import AppKit
import StreamletFeeds
import SwiftUI

/// Reads tracks from a page and shows them before they go into the queue.
@MainActor
final class ImportModel: ObservableObject {
    @Published var urlText = ""
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var preview: PageLoader.Result?

    private let loader = PageLoader()
    private var task: Task<Void, Never>?

    var url: URL? {
        let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), PageRoute.route(for: url) != nil else { return nil }
        return url
    }

    /// Takes a link from the clipboard when it is a page that Streamlet can read.
    func pasteLinkFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              text.count < 2000, let url = URL(string: text), PageRoute.route(for: url) != nil
        else { return }
        urlText = text
    }

    func load() {
        guard let url else {
            error = PageLoader.LoadError.unsupported.errorDescription
            return
        }
        cancel()
        isLoading = true
        error = nil
        task = Task {
            do {
                preview = try await loader.load(url)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    func cancel() {
        task?.cancel()
        loader.cancel()
        task = nil
        isLoading = false
        preview = nil
    }

    /// Adds the tracks to the list. With `send`, they also go into the service's queue.
    func add(to store: FeedStore, send: Bool) {
        guard let preview else { return }
        let added = store.add(preview.candidates, from: Origin(pageURL: preview.pageURL, pageTitle: preview.pageTitle),
                              send: send).count
        let skipped = preview.candidates.count - added
        error = skipped > 0 && !send ? "\(skipped) of the tracks were in the list already." : nil
        self.preview = nil
        urlText = ""
    }
}

struct QueueView: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var model: ImportModel
    @State private var selection = Set<UUID>()
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            importBar
                .padding(12)
            Divider()
            if let preview = model.preview {
                PreviewList(preview: preview, model: model, store: store)
            } else {
                queueList
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { urlFieldFocused = true }
    }

    private var importBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Link to a page with tracks", text: $model.urlText)
                    .textFieldStyle(.roundedBorder)
                    .focused($urlFieldFocused)
                    .onSubmit { model.load() }
                    .disabled(model.isLoading)
                if model.isLoading {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { model.cancel() }
                } else {
                    Button("Read Tracks") { model.load() }
                        .disabled(model.url == nil)
                }
            }
            if let error = model.error {
                Text(error)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var queueList: some View {
        VStack(spacing: 0) {
            if store.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text("No tracks yet")
                        .font(.headline)
                    Text("Paste a link to a page with tracks, for example a byte.fm show, a DJ set on YouTube, a Spotify playlist or a music blog. Streamlet finds the tracks in the open service and adds them to its queue.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(store.entries) { entry in
                        QueueRow(entry: entry, state: store.state(of: entry), serviceName: store.service?.name,
                                 isSent: store.isSent(entry), isWaiting: store.isWaiting(entry))
                            .tag(entry.id)
                    }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let service = store.service, store.canSend {
                        Button("Add to \(service.name) Queue") { store.send(ids) }
                    }
                    if ids.count == 1, let entry = store.entries.first(where: { ids.contains($0.id) }) {
                        if let service = store.service {
                            Button("Show in \(service.name)") { store.show(entry) }
                                .disabled(!store.state(of: entry).isFound)
                        }
                        Button("Open Source Page") { NSWorkspace.shared.open(entry.origin.pageURL) }
                    }
                    Divider()
                    Button("Remove") { store.remove(ids) }
                } primaryAction: { ids in
                    store.send(ids)
                }
                .onDeleteCommand { store.remove(selection) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let error = store.sendError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text(summary)
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Spacer()
                    if store.entries.contains(where: { $0.item.isAlbum && !store.isSent($0) }) {
                        AlbumSelectionPicker(store: store)
                    }
                    Menu("Remove") {
                        Button("Remove Added Tracks") { store.removeSent() }
                            .disabled(!store.entries.contains(where: store.isSent))
                        Button("Remove All") { store.removeAll() }
                    }
                    .fixedSize()
                    .disabled(store.entries.isEmpty)
                    if let service = store.service, store.canSend {
                        Button("Add All to \(service.name) Queue") { store.sendAll() }
                            .disabled(!store.entries.contains { !store.isSent($0) && !store.isWaiting($0) })
                    }
                }
            }
            .padding(12)
        }
    }

    private var summary: String {
        let open = store.entries.filter { !store.isSent($0) }
        guard let service = store.service else { return "\(open.count) not added · Open a service" }
        guard store.canSend else { return "\(open.count) not added · \(service.name) is not supported yet" }
        let found = open.filter { store.state(of: $0).isFound }.count
        return "\(open.count) not added · \(found) of them found on \(service.name)"
    }
}

private struct PreviewList: View {
    let preview: PageLoader.Result
    @ObservedObject var model: ImportModel
    @ObservedObject var store: FeedStore

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section(preview.pageTitle ?? preview.pageURL.host ?? "") {
                    ForEach(Array(preview.candidates.enumerated()), id: \.offset) { _, candidate in
                        ItemLabel(item: candidate.item, offset: candidate.offset)
                    }
                }
            }
            Divider()
            HStack {
                Text(count)
                    .font(.callout)
                    .foregroundColor(.secondary)
                Spacer()
                if preview.candidates.contains(where: { $0.item.isAlbum }) {
                    AlbumSelectionPicker(store: store)
                }
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                if let service = store.service, store.canSend {
                    Button("Add to List") { model.add(to: store, send: false) }
                    Button("Add to \(service.name) Queue") { model.add(to: store, send: true) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Add to List") { model.add(to: store, send: false) }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
    }

    private var count: String {
        let albums = preview.candidates.filter { if case .album = $0.item { return true } else { return false } }.count
        let tracks = preview.candidates.count - albums
        return [tracks > 0 ? "\(tracks) tracks" : nil, albums > 0 ? "\(albums) albums" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Which tracks of an album go to the queue: all of them, or only the most played.
private struct AlbumSelectionPicker: View {
    @ObservedObject var store: FeedStore

    var body: some View {
        Picker("Albums:", selection: $store.albumSelection) {
            Text("All Tracks").tag(AlbumSelection.all)
            Text("Top Track").tag(AlbumSelection.mostPlayed)
            Text("Top 2 Tracks").tag(AlbumSelection.twoMostPlayed)
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("Which tracks of an album go to the queue. Top tracks are the most played ones.")
    }
}

private extension QueueItem {
    var isAlbum: Bool {
        if case .album = self { return true }
        return false
    }
}

private struct QueueRow: View {
    let entry: QueueEntry
    let state: FeedStore.ResolveState
    let serviceName: String?
    let isSent: Bool
    let isWaiting: Bool

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isSent {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                        .help("Added to the \(serviceName ?? "service") queue")
                } else if isWaiting, !state.isFound {
                    ProgressView().controlSize(.mini).help("Goes to the queue when found")
                } else {
                    StateIcon(state: state)
                }
            }
            .frame(width: 16)
            ItemLabel(item: entry.item, offset: nil, source: entry.origin.pageTitle ?? entry.origin.pageURL.host)
        }
        .opacity(isSent ? 0.5 : 1)
    }
}

private struct ItemLabel: View {
    let item: QueueItem
    let offset: TimeInterval?
    var source: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if case .album = item {
                        Image(systemName: "square.stack")
                            .foregroundColor(.secondary)
                            .help("Album")
                    }
                    Text(title).lineLimit(1)
                }
                Text(subtitle)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let offset {
                Text(PlayerState.formatTime(offset))
                    .font(.callout.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
    }

    private var title: String {
        switch item {
        case .track(let readings):
            guard let ref = readings.first else { return "" }
            if let version = ref.version, !version.isEmpty { return "\(ref.title) (\(version))" }
            return ref.title
        case .album(let album):
            return album.title
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        switch item {
        case .track(let readings):
            let artists = readings.first?.artists ?? []
            parts.append(artists.isEmpty ? "Unknown artist" : artists.joined(separator: ", "))
        case .album(let album):
            parts.append(album.artists.joined(separator: ", "))
        }
        if let source { parts.append(source) }
        return parts.joined(separator: " · ")
    }
}

private struct StateIcon: View {
    let state: FeedStore.ResolveState

    var body: some View {
        switch state {
        case .unsupported, .pending:
            Image(systemName: "circle.dotted").foregroundColor(.secondary)
        case .resolving:
            ProgressView().controlSize(.mini)
        case .found:
            Image(systemName: "circle").foregroundColor(.accentColor).help("Found. Double-click to add it to the queue.")
        case .notFound:
            Image(systemName: "questionmark.circle").foregroundColor(.secondary).help("Not found in this service")
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundColor(.secondary).help("The search failed. Streamlet tries again later.")
        }
    }
}
