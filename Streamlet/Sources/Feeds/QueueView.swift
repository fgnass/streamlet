import AppKit
import StreamletFeeds
import SwiftUI

/// Reads tracks from a page and shows them before they go into the queue.
@MainActor
final class ImportModel: ObservableObject {
    @Published var urlText = ""
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published var preview: PageLoader.Result?
    /// A short help text under the field
    @Published var hint: String?
    /// What the right side of the window shows
    @Published var pane = QueuePane.list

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
        hint = nil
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

/// Colors of the import window: flat and dark, like the web players of the services.
private enum Look {
    static let background = Theme.panel
    static let text = Theme.text
    static let muted = Theme.secondaryText
    static let fill = Color.white.opacity(0.08)
    static let hover = Color.white.opacity(0.05)
    static let accent = Palette.fallback.accentColor
    static let danger = Color(red: 1.0, green: 0.604, blue: 0.561)
}

/// What the right side of the window shows
enum QueuePane: Hashable {
    case list
    case allNew
    case source(UUID)
}

/// The import window: the sources at the left; at the right the field for a link, then
/// the preview, the list or the tracks of a source.
struct QueueView: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var model: ImportModel
    @ObservedObject var sources: SourceStore
    @State private var selection = Set<UUID>()
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        ZStack {
            Look.background.ignoresSafeArea()
            HStack(spacing: 0) {
                SourceSidebar(store: store, sources: sources, pane: $model.pane) {
                    model.preview = nil
                    urlFieldFocused = true
                    model.hint = "Paste a link to a page with new music, then choose Save as Source."
                }
                .frame(width: 220)
                Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
                VStack(spacing: 0) {
                    importBar
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 14)
                    Hairline()
                    if let preview = model.preview {
                        PreviewList(preview: preview, model: model, store: store, sources: sources) { id in
                            model.pane = .source(id)
                        }
                    } else {
                        switch model.pane {
                        case .list:
                            queueList
                        case .allNew:
                            SourceItemsView(store: store, sources: sources, sourceID: nil, pane: $model.pane)
                        case .source(let id):
                            SourceItemsView(store: store, sources: sources, sourceID: id, pane: $model.pane)
                                .id(id)
                        }
                    }
                }
            }
        }
        .foregroundColor(Look.text)
        .environment(\.colorScheme, .dark)
        .tint(Look.accent)
        .frame(minWidth: 700, minHeight: 420)
        .onAppear {
            urlFieldFocused = true
            store.refreshSignIns()
            sources.refreshStale()
        }
        .onChange(of: model.pane) { _ in model.preview = nil }
        .onReceive(model.$preview) { preview in
            store.shownItems = preview?.candidates.map(\.item) ?? []
        }
    }

    // MARK: Import bar

    private var importBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Look.muted)
                    TextField("Link", text: $model.urlText,
                              prompt: Text("Link to a page with tracks").foregroundColor(Look.text.opacity(0.5)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($urlFieldFocused)
                        .onSubmit { model.load() }
                        .disabled(model.isLoading)
                    if model.isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(Look.fill))
                .overlay(
                    Capsule().strokeBorder(urlFieldFocused ? Look.text.opacity(0.85) : (model.error == nil ? .clear : Look.danger.opacity(0.6)),
                                           lineWidth: 1.5)
                )

                if model.isLoading {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(PillButtonStyle(kind: .plain))
                        .focusable(false)
                } else {
                    Button("Read Tracks") { model.load() }
                        .buttonStyle(PillButtonStyle())
                        .focusable(false)
                        .disabled(model.url == nil)
                }
            }
            HStack(spacing: 4) {
                Text("Import into")
                    .font(.system(size: 12))
                    .foregroundColor(Look.muted)
                ServiceMenu(store: store)
                Spacer()
            }
            .padding(.leading, 14)
            if let error = model.error ?? model.hint {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundColor(Look.muted)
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
                                .background(Look.background.padding(.horizontal, -40).padding(.vertical, -4))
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
                    .foregroundColor(Look.danger)
            }
            HStack(spacing: 12) {
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundColor(Look.muted)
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
                .tint(Look.muted)
                .disabled(store.entries.isEmpty)
                if let service = store.service, store.canSend {
                    Button("Add All") { store.sendAll() }
                        .buttonStyle(PillButtonStyle())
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
                .foregroundColor(Look.accent)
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
    @ObservedObject var sources: SourceStore
    /// Shows a source after it was saved
    let showSource: (UUID) -> Void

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
                        .foregroundColor(Look.muted)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            List {
                ForEach(Array(preview.candidates.enumerated()), id: \.offset) { _, candidate in
                    EntryRow(item: candidate.item, artwork: store.artwork(of: candidate.item), detail: nil, offset: candidate.offset) { EmptyView() }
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
                    .buttonStyle(PillButtonStyle(kind: .plain))
                    .keyboardShortcut(.cancelAction)
                    .focusable(false)
                if !sources.contains(preview.pageURL) {
                    Button("Save as Source") {
                        let id = sources.add(preview.pageURL, title: preview.pageTitle, items: preview.candidates)
                        model.cancel()
                        showSource(id)
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focusable(false)
                    .help("Shows this page at the left. Streamlet reads it again when you open this window, and marks the new tracks.")
                }
                if let service = store.service, store.canSend {
                    Button("Add to List") { model.add(to: store, send: false) }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .focusable(false)
                    Button("Add to Queue") { model.add(to: store, send: true) }
                        .buttonStyle(PillButtonStyle())
                        .help("Adds the tracks to the list and to the \(service.name) queue")
                        .keyboardShortcut(.defaultAction)
                        .focusable(false)
                } else {
                    Button("Add to List") { model.add(to: store, send: false) }
                        .buttonStyle(PillButtonStyle())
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
        .tint(Look.muted)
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

/// The service that the tracks go to. Another service opens in the web player, because
/// the queue belongs to its page. Services without sign-in come last.
private struct ServiceMenu: View {
    @ObservedObject var store: FeedStore
    @State private var pending: ServiceID?

    var body: some View {
        Menu {
            ForEach(services, id: \.self) { service in
                Button {
                    choose(service)
                } label: {
                    if service == store.service {
                        Label(title(of: service), systemImage: "checkmark")
                    } else {
                        Text(title(of: service))
                    }
                }
            }
        } label: {
            Text(store.service?.name ?? "Choose a Service")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tint(Look.text)
        .help("The service that gets the tracks. Another service opens in the player.")
        .onAppear { store.refreshSignIns() }
        .confirmationDialog("Open \(pending?.name ?? "")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        )) {
            Button("Open \(pending?.name ?? "")") {
                if let pending { store.switchService?(pending) }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("The playback in \(store.service?.name ?? "the player") stops.")
        }
    }

    private var services: [ServiceID] {
        let signedIn = store.signedIn ?? Set(ServiceID.allCases)
        return ServiceID.allCases.filter(signedIn.contains) + ServiceID.allCases.filter { !signedIn.contains($0) }
    }

    private func title(of service: ServiceID) -> String {
        guard let signedIn = store.signedIn, !signedIn.contains(service) else { return service.name }
        return "\(service.name) – not signed in"
    }

    private func choose(_ service: ServiceID) {
        guard service != store.service else { return }
        if store.isPlaying() {
            pending = service
        } else {
            store.switchService?(service)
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

/// Flat buttons like in the web players: a white pill for the main action, an outlined
/// one next to it, and plain text for Cancel.
private struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain }
    var kind: Kind = .primary

    func makeBody(configuration: Configuration) -> some View {
        PillButton(configuration: configuration, kind: kind)
    }

    private struct PillButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let active = isHovered && isEnabled
            configuration.label
                .font(.system(size: 13, weight: kind == .plain ? .regular : .semibold))
                .foregroundColor(kind == .primary ? .black : (kind == .plain && !active ? Look.muted : Look.text))
                .padding(.horizontal, kind == .plain ? 8 : 16)
                .frame(height: 32)
                .background(Capsule().fill(kind == .primary ? Color.white.opacity(active ? 1 : 0.92) : .clear))
                .overlay(Capsule().strokeBorder(kind == .secondary ? Color.white.opacity(active ? 0.7 : 0.3) : .clear, lineWidth: 1))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed && isEnabled ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.35)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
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
                .foregroundColor(Look.text.opacity(0.85))
                .lineLimit(1)
            if title != nil, let host = url.host {
                Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                    .font(.system(size: 11))
                    .foregroundColor(Look.muted)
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
                    .foregroundColor(Look.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if item.isAlbum {
                        Text("ALBUM")
                            .font(.system(size: 8.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(Look.muted)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Look.fill))
                    }
                    Text([subtitle, detail].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundColor(Look.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let offset {
                Text(PlayerState.formatTime(offset))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundColor(Look.muted)
            }
            status()
                .frame(width: 16)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(isHovered ? Look.hover : .clear))
        .onHover { isHovered = $0 }
    }

    @State private var isHovered = false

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

/// The cover from the service, or a gray tile until it is found.
private struct Cover: View {
    let url: URL?
    let seed: String
    let isAlbum: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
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
    }

    private var placeholder: some View {
        ZStack {
            Look.fill
            Image(systemName: isAlbum ? "opticaldisc" : "music.note")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Look.muted)
        }
    }
}

private struct EmptyQueue: View {
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Look.fill)
                Image(systemName: "music.note.list")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(Look.muted)
            }
            .frame(width: 84, height: 84)
            .padding(.bottom, 18)
            Text("No tracks yet")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
            Text("Paste a link to a page with tracks, for example a byte.fm show, a DJ set on YouTube, a Spotify playlist or a music blog. Streamlet finds the tracks in the open service and adds them to its queue.")
                .font(.system(size: 12.5))
                .foregroundColor(Look.muted)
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
            Image(systemName: "circle.dotted").foregroundColor(Look.muted.opacity(0.6))
                .help("Not searched yet")
        case .resolving:
            ProgressView().controlSize(.mini)
        case .found:
            Image(systemName: "circle").foregroundColor(Look.text.opacity(0.6))
                .help("Found on \(serviceName ?? "the service"). Double-click to add it to the queue.")
        case .notFound:
            Image(systemName: "questionmark.circle").foregroundColor(Look.muted)
                .help("Not found on \(serviceName ?? "this service")")
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundColor(Look.muted)
                .help("The search failed. Streamlet tries again later.")
        }
    }
}

// MARK: - Sources

/// The left side: the list, the new tracks of all sources, the sources, and pages that
/// were imported before and can become sources.
private struct SourceSidebar: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var sources: SourceStore
    @Binding var pane: QueuePane
    let addSource: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SidebarRow(title: "List", isSelected: pane == .list, action: { pane = .list }) {
                    SymbolIcon(name: "music.note.list")
                } trailing: {
                    Count(value: store.entries.filter { !store.isSent($0) }.count, isNew: false)
                }
                SidebarRow(title: "All New", isSelected: pane == .allNew, action: { pane = .allNew }) {
                    SymbolIcon(name: "sparkles")
                } trailing: {
                    if sources.loadingID != nil { ProgressView().controlSize(.mini) }
                    else { Count(value: sources.newCount, isNew: true) }
                }

                SidebarHeading(title: "Sources")
                ForEach(sources.sources) { source in
                    SidebarRow(title: source.title ?? source.url.host ?? "", isSelected: pane == .source(source.id),
                               action: { pane = .source(source.id) }) {
                        SiteIcon(image: sources.icon(for: source.url))
                    } trailing: {
                        if sources.loadingID == source.id {
                            ProgressView().controlSize(.mini)
                        } else if let error = sources.errors[source.id] {
                            Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundColor(Look.muted)
                                .help(error)
                        } else {
                            Count(value: source.newItems.count, isNew: true)
                        }
                    }
                    .contextMenu {
                        Button("Read Again") { sources.refresh(source.id) }
                        Button("Open Page") { NSWorkspace.shared.open(source.url) }
                        Divider()
                        Button("Remove Source") {
                            if pane == .source(source.id) { pane = .allNew }
                            sources.remove(source.id)
                        }
                    }
                }
                if sources.sources.isEmpty {
                    Text("Pages that you read for new music. Streamlet reads them again when you open this window.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Look.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                SidebarRow(title: "Add Source", isSelected: false, action: addSource) {
                    SymbolIcon(name: "plus")
                } trailing: { EmptyView() }

                pageSection("Imported Before", pages: importedPages)
                if sources.sources.isEmpty {
                    pageSection("Suggestions", pages: suggestions)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .background(Color.black.opacity(0.18))
    }

    @ViewBuilder
    private func pageSection(_ title: String, pages: [(title: String, url: URL)]) -> some View {
        if !pages.isEmpty {
            SidebarHeading(title: title)
            ForEach(pages, id: \.url) { page in
                SidebarRow(title: page.title, isSelected: false, muted: true, action: {
                    pane = .source(sources.add(page.url, title: page.title))
                }) {
                    SiteIcon(image: sources.icon(for: page.url))
                        .onAppear { sources.loadIcon(for: page.url) }
                } trailing: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundColor(Look.muted)
                }
                .help("Save \(page.url.host ?? "this page") as a source")
            }
        }
    }

    /// The pages of the list that are no source yet, the last import first
    private var importedPages: [(title: String, url: URL)] {
        var pages: [(title: String, url: URL)] = []
        for entry in store.entries.reversed() {
            let url = entry.origin.pageURL
            guard !sources.contains(url), !pages.contains(where: { Source.samePage($0.url, url) }) else { continue }
            pages.append((entry.origin.pageTitle.flatMap { Source.shortTitle($0, url: url) } ?? url.host ?? url.absoluteString, url))
            if pages.count == 6 { break }
        }
        return pages
    }

    /// Pages that Streamlet knows, for a start without sources
    private var suggestions: [(title: String, url: URL)] {
        SourceSuggestion.all.filter { suggestion in
            !importedPages.contains { Source.samePage($0.url, suggestion.url) }
        }
    }
}

private struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundColor(Look.muted.opacity(0.8))
            .padding(.horizontal, 10)
            .padding(.top, 16)
            .padding(.bottom, 4)
    }
}

private struct SidebarRow<Icon: View, Trailing: View>: View {
    let title: String
    let isSelected: Bool
    var muted = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let trailing: () -> Trailing
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon().frame(width: 18, height: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(muted && !isHovered ? Look.muted : Look.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.white.opacity(0.10) : (isHovered ? Look.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct SymbolIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Look.muted)
    }
}

/// The icon of a site, or a globe until it is there
private struct SiteIcon: View {
    let image: NSImage?

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Look.fill)
                Image(systemName: "globe").font(.system(size: 10)).foregroundColor(Look.muted)
            }
        }
    }
}

private struct Count: View {
    let value: Int
    let isNew: Bool

    var body: some View {
        if value > 0 {
            Text("\(value)")
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundColor(isNew ? .black : Look.muted)
                .padding(.horizontal, 6)
                .frame(minWidth: 18, minHeight: 16)
                .background(Capsule().fill(isNew ? Look.accent : Look.fill))
        }
    }
}

/// The tracks of one source, or the new tracks of all sources. New tracks have a dot.
/// When the view goes away, its tracks count as seen.
private struct SourceItemsView: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var sources: SourceStore
    /// nil for the new tracks of all sources
    let sourceID: UUID?
    @Binding var pane: QueuePane
    @State private var selection = Set<String>()

    private struct Row: Identifiable {
        let id: String
        let source: Source
        let candidate: Candidate
    }

    private var shownSources: [Source] {
        if let sourceID { return sources.source(sourceID).map { [$0] } ?? [] }
        return sources.sources.filter { !$0.newItems.isEmpty }
    }

    private func rows(of source: Source) -> [Row] {
        let items = sourceID == nil ? source.newItems : source.items
        return items.enumerated().map { Row(id: "\(source.id)-\($0.offset)", source: source, candidate: $0.element) }
    }

    private var allRows: [Row] { shownSources.flatMap(rows) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if allRows.isEmpty {
                emptyState
            } else {
                List(selection: $selection) {
                    ForEach(shownSources) { source in
                        Section {
                            ForEach(rows(of: source)) { row in
                                EntryRow(item: row.candidate.item, artwork: store.artwork(of: row.candidate.item),
                                         detail: nil, offset: row.candidate.offset) {
                                    status(of: row)
                                }
                                .tag(row.id)
                                .listRowSeparator(.hidden)
                            }
                        } header: {
                            if sourceID == nil {
                                HStack(spacing: 6) {
                                    SiteIcon(image: sources.icon(for: source.url)).frame(width: 14, height: 14)
                                    SourceHeader(title: source.title, url: source.url)
                                }
                                .background(Look.background.padding(.horizontal, -40).padding(.vertical, -4))
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let service = store.service, store.canSend {
                        Button("Add to \(service.name) Queue") { add(ids, send: true) }
                    }
                    Button("Add to List") { add(ids, send: false) }
                } primaryAction: { ids in
                    add(ids, send: store.canSend)
                }
            }
            Hairline()
            footer
        }
        .onAppear { showItems() }
        .onChange(of: allRows.map(\.candidate.item)) { _ in showItems() }
        .onDisappear(perform: markSeen)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let source = sourceID.flatMap(sources.source) {
                SiteIcon(image: sources.icon(for: source.url)).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title ?? source.url.host ?? "")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitle(of: source))
                        .font(.system(size: 12))
                        .foregroundColor(Look.muted)
                        .lineLimit(1)
                }
                Spacer()
                Button { sources.refresh(source.id) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PillButtonStyle(kind: .plain))
                    .help("Read the page again")
                    .disabled(sources.loadingID == source.id)
                Menu {
                    Button("Open Page") { NSWorkspace.shared.open(source.url) }
                    Divider()
                    Button("Remove Source") {
                        pane = .allNew
                        sources.remove(source.id)
                    }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .tint(Look.muted)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All New")
                        .font(.system(size: 15, weight: .semibold))
                    Text(allNewSubtitle)
                        .font(.system(size: 12))
                        .foregroundColor(Look.muted)
                }
                Spacer()
                Button { sources.refreshAll() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PillButtonStyle(kind: .plain))
                    .help("Read all sources again")
                    .disabled(sources.loadingID != nil || sources.sources.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            if sources.loadingID != nil {
                ProgressView().controlSize(.small)
                Text("Reading…").font(.system(size: 12.5)).foregroundColor(Look.muted)
            } else if let id = sourceID, let error = sources.errors[id] {
                Text(error).font(.system(size: 12.5)).foregroundColor(Look.muted).multilineTextAlignment(.center)
            } else {
                Text(sourceID == nil ? (sources.sources.isEmpty ? "No sources yet" : "Nothing new") : "No tracks on this page")
                    .font(.system(size: 15, weight: .semibold))
                Text(sourceID == nil && sources.sources.isEmpty
                     ? "Save a page as a source, or pick one at the left."
                     : "Streamlet reads the sources again when you open this window.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Look.muted)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if allRows.contains(where: { $0.candidate.item.isAlbum }) {
                AlbumSelectionPicker(store: store)
            }
            Spacer()
            Button("Add to List") { add(targetIDs, send: false) }
                .buttonStyle(PillButtonStyle(kind: store.canSend ? .secondary : .primary))
                .focusable(false)
                .disabled(targetIDs.isEmpty)
            if let service = store.service, store.canSend {
                Button(primaryTitle) { add(targetIDs, send: true) }
                    .buttonStyle(PillButtonStyle())
                    .focusable(false)
                    .help("Adds the tracks to the list and to the \(service.name) queue")
                    .disabled(targetIDs.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The selected tracks; without a selection the new ones; without new ones all of them.
    private var targetIDs: Set<String> {
        if !selection.isEmpty { return selection }
        let rows = allRows
        let new = rows.filter { $0.source.isNew($0.candidate.item) }
        return Set((new.isEmpty ? rows : new).map(\.id))
    }

    private var primaryTitle: String {
        if !selection.isEmpty { return "Add Selected to Queue" }
        return allRows.contains { $0.source.isNew($0.candidate.item) } ? "Add New to Queue" : "Add All to Queue"
    }

    @ViewBuilder
    private func status(of row: Row) -> some View {
        if let entry = store.entries.first(where: { $0.item == row.candidate.item }), store.isSent(entry) {
            Image(systemName: "checkmark.circle.fill").foregroundColor(Look.accent)
                .help("In the \(store.service?.name ?? "service") queue")
        } else if row.source.isNew(row.candidate.item) {
            Circle().fill(Look.accent).frame(width: 7, height: 7).help("New since you looked last time")
        }
    }

    private func subtitle(of source: Source) -> String {
        var parts = [source.url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""]
        if sources.loadingID == source.id {
            parts.append("Reading…")
        } else if let date = source.loadedAt {
            parts.append("Read " + RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date()))
        }
        let new = source.newItems.count
        if new > 0 { parts.append("\(new) new") }
        return parts.joined(separator: " · ")
    }

    private var allNewSubtitle: String {
        let count = allRows.count
        let from = shownSources.count
        guard count > 0 else { return sources.loadingID != nil ? "Reading the sources…" : "From \(sources.sources.count) sources" }
        return "\(count) new from \(from) \(from == 1 ? "source" : "sources")"
    }

    /// Adds tracks in page order, each source with its own origin.
    private func add(_ ids: Set<String>, send: Bool) {
        for source in shownSources {
            let chosen = rows(of: source).filter { ids.contains($0.id) }.map(\.candidate)
            guard !chosen.isEmpty else { continue }
            store.add(chosen, from: Origin(pageURL: source.url, pageTitle: source.title), send: send)
            sources.markSeen(chosen.map(\.item), in: source.id)
        }
        selection = []
    }

    private func showItems() {
        store.shownItems = allRows.map(\.candidate.item)
    }

    private func markSeen() {
        for source in shownSources {
            sources.markSeen(rows(of: source).map(\.candidate.item), in: source.id)
        }
    }
}
