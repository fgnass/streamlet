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

/// The import window. It looks like the service chooser: dark, with the colors of the
/// app icon as a soft glow, glass fields and the icon gradient for the main action.
struct QueueView: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var model: ImportModel
    @State private var selection = Set<UUID>()
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        ZStack {
            Chooser.ink.ignoresSafeArea()
            ChooserGlow().opacity(0.32).ignoresSafeArea()
            VStack(spacing: 0) {
                importBar
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 14)
                Hairline()
                if let preview = model.preview {
                    PreviewList(preview: preview, model: model, store: store)
                } else {
                    queueList
                }
            }
        }
        .foregroundColor(Chooser.text)
        .environment(\.colorScheme, .dark)
        .tint(Chooser.orange)
        .frame(minWidth: 460, minHeight: 380)
        .onAppear { urlFieldFocused = true }
    }

    // MARK: Import bar

    private var importBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Chooser.mutedText)
                    TextField("Link", text: $model.urlText,
                              prompt: Text("Link to a page with tracks").foregroundColor(Chooser.text.opacity(0.5)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($urlFieldFocused)
                        .onSubmit { model.load() }
                        .disabled(model.isLoading)
                    if model.isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .glass(cornerRadius: 9, edge: model.error == nil ? nil : Chooser.danger.opacity(0.6), shadow: .black.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Chooser.orange, lineWidth: 2)
                        .padding(-3)
                        .opacity(urlFieldFocused ? 0.9 : 0)
                )

                if model.isLoading {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(QuietButtonStyle(height: 34))
                        .focusable(false)
                } else {
                    Button("Read Tracks") { model.load() }
                        .buttonStyle(IconGradientButtonStyle(height: 34))
                        .focusable(false)
                        .disabled(model.url == nil)
                }
            }
            if let error = model.error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundColor(Chooser.mutedText)
                    .padding(.leading, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: List

    private var queueList: some View {
        VStack(spacing: 0) {
            if store.entries.isEmpty {
                EmptyQueue()
            } else {
                List(selection: $selection) {
                    ForEach(groups, id: \.id) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                EntryRow(item: entry.item, artwork: store.artwork(of: entry),
                                         detail: detail(of: entry), offset: entry.origin.offset) {
                                    status(of: entry)
                                }
                                .opacity(store.isSent(entry) ? 0.45 : 1)
                                .tag(entry.id)
                                .listRowSeparator(.hidden)
                            }
                        } header: {
                            SourceHeader(title: group.origin.pageTitle, url: group.origin.pageURL)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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
            Hairline()
            footer
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = store.sendError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundColor(Chooser.danger)
            }
            HStack(spacing: 12) {
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundColor(Chooser.mutedText)
                    .lineLimit(1)
                    .help(store.service.map { "Found on \($0.name)" } ?? "")
                Spacer(minLength: 8)
                if store.entries.contains(where: { $0.item.isAlbum && !store.isSent($0) }) {
                    AlbumSelectionPicker(store: store)
                }
                Menu("Remove") {
                    Button("Remove Added Tracks") { store.removeSent() }
                        .disabled(!store.entries.contains(where: store.isSent))
                    Button("Remove All") { store.removeAll() }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundColor(Chooser.mutedText)
                .disabled(store.entries.isEmpty)
                if let service = store.service, store.canSend {
                    Button("Add All") { store.sendAll() }
                        .buttonStyle(IconGradientButtonStyle(height: 30))
                        .focusable(false)
                        .help("Adds all tracks to the \(service.name) queue")
                        .disabled(!store.entries.contains { !store.isSent($0) && !store.isWaiting($0) })
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Entries in a row from the same page share a header.
    private var groups: [(id: UUID, origin: Origin, entries: [QueueEntry])] {
        var result: [(id: UUID, origin: Origin, entries: [QueueEntry])] = []
        for entry in store.entries {
            if let last = result.last, last.origin.pageURL == entry.origin.pageURL {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append((entry.id, entry.origin, [entry]))
            }
        }
        return result
    }

    private func detail(of entry: QueueEntry) -> String? {
        guard entry.item.isAlbum else { return nil }
        if case .found(_, let count?) = store.state(of: entry) {
            return count == 1 ? "1 track" : "\(count) tracks"
        }
        return nil
    }

    @ViewBuilder
    private func status(of entry: QueueEntry) -> some View {
        let state = store.state(of: entry)
        if store.isSent(entry) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(LinearGradient(colors: [Chooser.raspberry, Chooser.orange], startPoint: .bottomLeading, endPoint: .topTrailing))
                .help("In the \(store.service?.name ?? "service") queue")
        } else if store.isWaiting(entry), !state.isFound {
            ProgressView().controlSize(.mini).help("Goes to the queue when found")
        } else {
            StateIcon(state: state, serviceName: store.service?.name)
        }
    }

    private var summary: String {
        let open = store.entries.filter { !store.isSent($0) }
        guard let service = store.service else { return "\(open.count) open · Open a service" }
        guard store.canSend else { return "\(open.count) open · \(service.name) is not supported yet" }
        let found = open.filter { store.state(of: $0).isFound }.count
        return "\(open.count) open · \(found) found"
    }
}

// MARK: - Preview

private struct PreviewList: View {
    let preview: PageLoader.Result
    @ObservedObject var model: ImportModel
    @ObservedObject var store: FeedStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preview.pageTitle ?? preview.pageURL.host ?? "")
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.2)
                        .lineLimit(2)
                    Text([preview.pageURL.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }, count]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundColor(Chooser.mutedText)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            List {
                ForEach(Array(preview.candidates.enumerated()), id: \.offset) { _, candidate in
                    EntryRow(item: candidate.item, artwork: nil, detail: nil, offset: candidate.offset) { EmptyView() }
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            Hairline()
            HStack(spacing: 10) {
                if preview.candidates.contains(where: { $0.item.isAlbum }) {
                    AlbumSelectionPicker(store: store)
                }
                Spacer()
                Button("Cancel") { model.cancel() }
                    .buttonStyle(QuietButtonStyle(height: 30))
                    .keyboardShortcut(.cancelAction)
                    .focusable(false)
                if let service = store.service, store.canSend {
                    Button("Add to List") { model.add(to: store, send: false) }
                        .buttonStyle(GlassButtonStyle())
                        .focusable(false)
                    Button("Add to Queue") { model.add(to: store, send: true) }
                        .buttonStyle(IconGradientButtonStyle(height: 30))
                        .help("Adds the tracks to the list and to the \(service.name) queue")
                        .keyboardShortcut(.defaultAction)
                        .focusable(false)
                } else {
                    Button("Add to List") { model.add(to: store, send: false) }
                        .buttonStyle(IconGradientButtonStyle(height: 30))
                        .keyboardShortcut(.defaultAction)
                        .focusable(false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var count: String {
        let albums = preview.candidates.filter { $0.item.isAlbum }.count
        let tracks = preview.candidates.count - albums
        return [tracks > 0 ? (tracks == 1 ? "1 track" : "\(tracks) tracks") : nil,
                albums > 0 ? (albums == 1 ? "1 album" : "\(albums) albums") : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - Parts

/// Which tracks of an album go to the queue: all of them, or only the most played.
private struct AlbumSelectionPicker: View {
    @ObservedObject var store: FeedStore

    var body: some View {
        Menu {
            Picker("Tracks of Albums", selection: $store.albumSelection) {
                ForEach(AlbumSelection.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text("Albums: \(Self.title(of: store.albumSelection))")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Which tracks of an album go to the queue. Top tracks are the most played ones.")
    }

    static func title(of selection: AlbumSelection) -> String {
        switch selection {
        case .all: return "All Tracks"
        case .mostPlayed: return "Top Track"
        case .twoMostPlayed: return "Top 2 Tracks"
        }
    }
}

private extension QueueItem {
    var isAlbum: Bool {
        if case .album = self { return true }
        return false
    }
}

private struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }
}

/// A secondary button on glass, next to the gradient button.
private struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(Chooser.text)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .glass(cornerRadius: 8, highlighted: configuration.isPressed, shadow: .black.opacity(0.5))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// The page that a group of entries comes from.
private struct SourceHeader: View {
    let title: String?
    let url: URL

    var body: some View {
        HStack(spacing: 6) {
            Text(title ?? url.host ?? url.absoluteString)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Chooser.text.opacity(0.85))
                .lineLimit(1)
            if title != nil, let host = url.host {
                Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                    .font(.system(size: 11))
                    .foregroundColor(Chooser.mutedText)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

/// A track or album with its cover, title and artists.
private struct EntryRow<Status: View>: View {
    let item: QueueItem
    let artwork: URL?
    let detail: String?
    let offset: TimeInterval?
    @ViewBuilder let status: () -> Status

    var body: some View {
        HStack(spacing: 11) {
            Cover(url: artwork, seed: title + subtitle, isAlbum: item.isAlbum)
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Chooser.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if item.isAlbum {
                        Text("ALBUM")
                            .font(.system(size: 8.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(Chooser.orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Chooser.orange.opacity(0.14)))
                    }
                    Text([subtitle, detail].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundColor(Chooser.mutedText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let offset {
                Text(PlayerState.formatTime(offset))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundColor(Chooser.mutedText)
            }
            status()
                .frame(width: 16)
        }
        .padding(.vertical, 3)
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
        switch item {
        case .track(let readings):
            let artists = readings.first?.artists ?? []
            return artists.isEmpty ? "Unknown artist" : artists.joined(separator: ", ")
        case .album(let album):
            return album.artists.joined(separator: ", ")
        }
    }
}

/// The cover from the service, or a tile in the colors of the app icon until it is found.
private struct Cover: View {
    let url: URL?
    let seed: String
    let isAlbum: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            placeholder
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if case .success(let image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
    }

    /// Each entry gets its own mix of raspberry and orange, so a list of tiles is not flat.
    private var placeholder: some View {
        let hash = seed.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ $1.value }
        let angle = Double(hash % 360)
        let mix = Double((hash >> 9) % 100) / 100
        return ZStack {
            LinearGradient(
                colors: [Chooser.raspberry.opacity(0.55 + 0.3 * mix), Chooser.orange.opacity(0.35 + 0.3 * (1 - mix))],
                startPoint: UnitPoint(x: 0.5 + 0.5 * cos(angle * .pi / 180), y: 0.5 + 0.5 * sin(angle * .pi / 180)),
                endPoint: UnitPoint(x: 0.5 - 0.5 * cos(angle * .pi / 180), y: 0.5 - 0.5 * sin(angle * .pi / 180))
            )
            Color.black.opacity(0.25)
            Image(systemName: isAlbum ? "opticaldisc" : "music.note")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.75))
        }
    }
}

private struct EmptyQueue: View {
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color.white.opacity(0.001))
                    .glass(cornerRadius: 42, shadow: .black.opacity(0.7))
                Image(systemName: "music.note.list")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: [Chooser.raspberry, Chooser.orange],
                                                    startPoint: .bottomLeading, endPoint: .topTrailing))
            }
            .frame(width: 84, height: 84)
            .padding(.bottom, 18)
            Text("No tracks yet")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
            Text("Paste a link to a page with tracks, for example a byte.fm show, a DJ set on YouTube, a Spotify playlist or a music blog. Streamlet finds the tracks in the open service and adds them to its queue.")
                .font(.system(size: 12.5))
                .foregroundColor(Chooser.mutedText)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 330)
                .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StateIcon: View {
    let state: FeedStore.ResolveState
    let serviceName: String?

    var body: some View {
        switch state {
        case .unsupported, .pending:
            Image(systemName: "circle.dotted").foregroundColor(Chooser.mutedText.opacity(0.6))
                .help("Not searched yet")
        case .resolving:
            ProgressView().controlSize(.mini)
        case .found:
            Image(systemName: "circle").foregroundColor(Chooser.orange)
                .help("Found on \(serviceName ?? "the service"). Double-click to add it to the queue.")
        case .notFound:
            Image(systemName: "questionmark.circle").foregroundColor(Chooser.mutedText)
                .help("Not found on \(serviceName ?? "this service")")
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundColor(Chooser.mutedText)
                .help("The search failed. Streamlet tries again later.")
        }
    }
}
