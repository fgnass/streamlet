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

    func addToQueue(_ store: FeedStore) {
        guard let preview else { return }
        let added = store.add(preview.candidates, from: Origin(pageURL: preview.pageURL, pageTitle: preview.pageTitle))
        let skipped = preview.candidates.count - added
        error = skipped > 0 ? "\(skipped) of the tracks were in the queue already." : nil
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
                TextField("Link to a byte.fm, YouTube or Spotify page", text: $model.urlText)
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
                    Text("The queue is empty")
                        .font(.headline)
                    Text("Paste a link to a page with tracks, for example a byte.fm show, a DJ set on YouTube or a Spotify playlist.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(store.entries) { entry in
                        QueueRow(entry: entry, state: store.state(of: entry))
                            .tag(entry.id)
                    }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if ids.count == 1, let entry = store.entries.first(where: { ids.contains($0.id) }) {
                        Button("Play") { store.play(entry) }
                            .disabled(!store.state(of: entry).isFound)
                        Button("Open Source Page") { NSWorkspace.shared.open(entry.origin.pageURL) }
                    }
                    Button("Remove") { store.remove(ids) }
                } primaryAction: { ids in
                    if ids.count == 1, let entry = store.entries.first(where: { ids.contains($0.id) }) {
                        store.play(entry)
                    }
                }
                .onDeleteCommand { store.remove(selection) }
            }
            Divider()
            HStack {
                Text(summary)
                    .font(.callout)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Remove Played") { store.removePlayed() }
                    .disabled(!store.entries.contains(where: \.played))
                Button("Clear") { store.removeAll() }
                    .disabled(store.entries.isEmpty)
            }
            .padding(12)
        }
    }

    private var summary: String {
        let waiting = store.entries.filter { !$0.played }.count
        guard let service = store.service else { return "\(waiting) waiting · Open a service to play" }
        let found = store.entries.filter { !$0.played && store.state(of: $0).isFound }.count
        if store.entries.contains(where: { store.state(of: $0) == .unsupported }) {
            return "\(waiting) waiting · \(service.name) is not supported yet"
        }
        return "\(waiting) waiting · \(found) found on \(service.name)"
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
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Add to Queue") { model.addToQueue(store) }
                    .keyboardShortcut(.defaultAction)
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

private struct QueueRow: View {
    let entry: QueueEntry
    let state: FeedStore.ResolveState

    var body: some View {
        HStack(spacing: 8) {
            StateIcon(state: state)
                .frame(width: 16)
            ItemLabel(item: entry.item, offset: nil, source: entry.origin.pageTitle ?? entry.origin.pageURL.host)
        }
        .opacity(entry.played ? 0.5 : 1)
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
            Image(systemName: "play.circle").foregroundColor(.accentColor).help("Double-click to play")
        case .notFound:
            Image(systemName: "questionmark.circle").foregroundColor(.secondary).help("Not found in this service")
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundColor(.secondary).help("The search failed. Streamlet tries again later.")
        }
    }
}

extension FeedStore.ResolveState {
    var isFound: Bool {
        if case .found = self { return true }
        return false
    }
}
