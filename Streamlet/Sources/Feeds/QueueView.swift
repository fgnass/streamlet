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
    @Published var pane = QueuePane.allNew
    /// Reading the page of the preview again with the language model of macOS
    @Published private(set) var modelState = ModelState.idle

    enum ModelState: Equatable {
        case idle
        /// since: when the reading started
        case reading(since: Date)
        case failed(String)
        /// cut: the time ran out before the model read the whole page
        case done(cut: Bool)
    }

    private let loader = PageLoader()
    private var task: Task<Void, Never>?
    private let modelLoader = PageLoader()
    private var modelTask: Task<Void, Never>?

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
            } catch PageLoader.LoadError.noTracks where Self.canReadWithModel(url) {
                // The rules found nothing: the language model can still try.
                preview = PageLoader.Result(pageURL: url, pageTitle: nil, candidates: [])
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
        cancelModel()
    }

    // MARK: Language model

    /// Pages of players (YouTube, Spotify) have their track lists from the service:
    /// the model cannot do better there.
    static func canReadWithModel(_ url: URL) -> Bool {
        guard PageModelReader.isAvailable, let route = PageRoute.route(for: url) else { return false }
        return route.extractor != .youtube && route.extractor != .spotifyEmbed
    }

    /// Reads the page of the preview again with the language model. Its songs and albums
    /// take the place of the ones that the rules found. Tracks with a link of a service
    /// (from a player in the page) stay.
    func readWithModel() {
        guard let preview else { return }
        cancelModel()
        modelState = .reading(since: Date())
        let url = preview.pageURL
        modelTask = Task {
            do {
                let page = try await modelLoader.loadText(url)
                let reading = try await PageModelReader.read(page.text, pageTitle: page.title)
                let found = reading.candidates
                try Task.checkCancellation()
                guard self.preview?.pageURL == url else { return }
                guard !found.isEmpty else {
                    modelState = .failed(reading.isCut ? "The time ran out before the AI found tracks on this page."
                                                       : "The AI found no tracks on this page.")
                    return
                }
                let linked = self.preview?.candidates.filter { !$0.knownLinks.isEmpty } ?? []
                self.preview?.candidates = GenericReader.merge(found + linked)
                if self.preview?.pageTitle == nil { self.preview?.pageTitle = page.title }
                modelState = .done(cut: reading.isCut)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { modelState = .failed(error.localizedDescription) }
            }
        }
    }

    func cancelModel() {
        modelTask?.cancel()
        modelLoader.cancel()
        modelTask = nil
        modelState = .idle
    }

    /// The tracks go into the queue or the playlist of the open service, each as soon as it
    /// is found. The preview stays and shows how far they are.
    func add(to store: FeedStore, destination: Destination) {
        guard let preview else { return }
        store.add(preview.candidates, from: Origin(pageURL: preview.pageURL, pageTitle: preview.pageTitle), to: destination)
        error = nil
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
    case allNew
    case source(UUID)
}

/// The import window: the sources at the left; at the right the field for a link, then
/// the preview, the list or the tracks of a source.
struct QueueView: View {
    @ObservedObject var store: FeedStore
    @ObservedObject var model: ImportModel
    @ObservedObject var sources: SourceStore
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        NavigationSplitView {
            SourceSidebar(store: store, sources: sources, pane: $model.pane) {
                model.preview = nil
                urlFieldFocused = true
                model.hint = "Paste a link to a page with new music, then choose Save as Source."
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        } detail: {
            ZStack {
                Look.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    // The field sits in the title bar, like the address field of a browser.
                    importBar
                        .padding(.horizontal, 16)
                        .padding(.top, 9)
                        .padding(.bottom, 10)
                    Hairline()
                    if let preview = model.preview {
                        PreviewList(preview: preview, model: model, store: store, sources: sources) { id in
                            model.pane = .source(id)
                        }
                    } else {
                        switch model.pane {
                        case .allNew:
                            SourceItemsView(store: store, sources: sources, sourceID: nil, pane: $model.pane)
                        case .source(let id):
                            SourceItemsView(store: store, sources: sources, sourceID: id, pane: $model.pane)
                                .id(id)
                        }
                    }
                    if let error = store.sendError {
                        SendErrorBar(message: error) { store.sendError = nil }
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .foregroundColor(Look.text)
        .environment(\.colorScheme, .dark)
        .tint(Look.accent)
        .frame(minWidth: 760, minHeight: 420)
        .onAppear {
            urlFieldFocused = true
            store.refreshSignIns()
            sources.refreshStale()
        }
        // The queue changes while the music plays: what is in it is read again now and then.
        .task {
            while !Task.isCancelled {
                store.refreshContents()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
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
            if let error = model.error ?? model.hint {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundColor(Look.muted)
                    .padding(.leading, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}

/// What went wrong when the tracks went to the service, and how to try again
private struct SendErrorBar: View {
    let message: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Look.danger)
            Text(message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .foregroundColor(Look.muted)
                .help("Hide this message")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Look.danger.opacity(0.14))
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
                if !sources.contains(preview.pageURL) {
                    Button {
                        let id = sources.add(preview.pageURL, title: preview.pageTitle, items: preview.candidates)
                        model.cancel()
                        showSource(id)
                    } label: {
                        Label("Save as Source", systemImage: "plus")
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focusable(false)
                    .help("Shows this page at the left. Streamlet reads it again when you open this window, and marks the new tracks.")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            List {
                ForEach(Array(store.available(preview.candidates).enumerated()), id: \.offset) { _, candidate in
                    EntryRow(item: candidate.item, artwork: store.artwork(of: candidate.item), detail: nil, offset: candidate.offset) {
                        ItemStatus(store: store, item: candidate.item)
                    }
                        .listRowSeparator(.hidden)
                }
                if ImportModel.canReadWithModel(preview.pageURL) {
                    ModelReadRow(model: model, isEmpty: preview.candidates.isEmpty)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            Hairline()
            HStack(spacing: 10) {
                ServiceMenu(store: store)
                if preview.candidates.contains(where: { $0.item.isAlbum }) {
                    AlbumSelectionPicker(store: store)
                }
                Spacer()
                Button(previewIsAdded ? "Close" : "Cancel") { model.cancel() }
                    .buttonStyle(PillButtonStyle(kind: .plain))
                    .keyboardShortcut(.cancelAction)
                    .focusable(false)
                SendButtons(store: store, disabled: false) { model.add(to: store, destination: $0) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    /// True when the tracks of the preview are in the queue or the playlist, or wait for one
    private var previewIsAdded: Bool {
        guard let service = store.service else { return false }
        let shown = store.available(preview.candidates)
        return !shown.isEmpty && shown.allSatisfy { candidate in
            store.entries.contains { $0.item == candidate.item && $0.sendTo == service }
                || [Destination.queue, .playlist].contains { store.presence(of: candidate.item, in: $0).map { $0.count == $0.total } ?? false }
        }
    }

    private var count: String {
        let shown = store.available(preview.candidates)
        let albums = shown.filter { $0.item.isAlbum }.count
        let tracks = shown.count - albums
        let missing = preview.candidates.count - shown.count
        return [tracks > 0 ? (tracks == 1 ? "1 track" : "\(tracks) tracks") : nil,
                albums > 0 ? (albums == 1 ? "1 album" : "\(albums) albums") : nil,
                missing > 0 ? "\(missing) not on \(store.service?.name ?? "the service")" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// The offer to read the page again with the language model of macOS, at the end of the preview.
private struct ModelReadRow: View {
    @ObservedObject var model: ImportModel
    /// True when the rules found nothing on the page
    let isEmpty: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            switch model.modelState {
            case .idle:
                text(isEmpty
                     ? "Streamlet found no tracks on this page. The on-device AI of your Mac can read it instead. This can take up to a minute."
                     : "Tracks missing or wrong? The on-device AI of your Mac can read the page again. This can take up to a minute.")
                Spacer()
                Button { model.readWithModel() } label: { Label("Read with AI", systemImage: "sparkles") }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focusable(false)
            case .reading(let since):
                ProgressView().controlSize(.small)
                TimelineView(.periodic(from: since, by: 1)) { context in
                    text("Reading the page with on-device AI… \(Int(context.date.timeIntervalSince(since))) s")
                        .monospacedDigit()
                }
                    .help("Streamlet stops after \(Int(PageModelReader.timeLimit)) seconds and keeps what it found.")
                Spacer()
                Button("Stop") { model.cancelModel() }
                    .buttonStyle(PillButtonStyle(kind: .plain))
                    .focusable(false)
            case .failed(let message):
                text(message)
                Spacer()
                Button("Try Again") { model.readWithModel() }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .focusable(false)
            case .done(let cut):
                Image(systemName: "sparkles").foregroundColor(Look.muted)
                text(cut ? "Read with on-device AI. The time ran out before the end of the page."
                         : "Read with the on-device AI of your Mac.")
                Spacer()
            }
        }
        .padding(.vertical, 10)
    }

    private func text(_ string: String) -> some View {
        Text(string)
            .font(.system(size: 12))
            .foregroundColor(Look.muted)
            .fixedSize(horizontal: false, vertical: true)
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

/// The two ways to add tracks: into the queue of the player, or into the "Streamlet"
/// playlist, which keeps them when the queue changes.
private struct SendButtons: View {
    @ObservedObject var store: FeedStore
    let disabled: Bool
    let action: (Destination) -> Void

    var body: some View {
        if store.canAddToPlaylist {
            Button("Add to Playlist") { action(.playlist) }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .focusable(false)
                .help("Adds the tracks to the “\(ServicePlaylist.title)” playlist in your \(store.service?.name ?? "") account. They stay there when the queue changes. Streamlet makes it when it is not there.")
                .disabled(disabled)
        }
        Button("Enqueue") { action(.queue) }
            .buttonStyle(PillButtonStyle())
            .keyboardShortcut(.defaultAction)
            .focusable(false)
            .help(store.service.map { "Adds the tracks to the queue of the \($0.name) player" } ?? "Open a service first")
            .disabled(disabled || !store.canSend)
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
                Toggle(isOn: Binding(get: { service == store.service }, set: { _ in choose(service) })) {
                    Label {
                        Text(title(of: service))
                    } icon: {
                        if let icon = service.menuIcon { Image(nsImage: icon) }
                    }
                }
            }
            if let service = store.service {
                Divider()
                Button("Show Queue in \(service.name)") { store.showQueue() }
                if store.canAddToPlaylist {
                    Button("Show Playlist “\(ServicePlaylist.title)” in \(service.name)") { store.showPlaylist() }
                        .disabled(!store.canShowPlaylist)
                }
            }
        } label: {
            Label {
                Text(store.service?.name ?? "Choose a Service")
            } icon: {
                if let icon = store.service?.menuIcon { Image(nsImage: icon) }
            }
            .labelStyle(.titleAndIcon)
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

/// Where a track is: in the queue, on its way, not found, or new on its page
private struct ItemStatus: View {
    @ObservedObject var store: FeedStore
    let item: QueueItem
    var isNew = false

    var body: some View {
        let entry = store.entries.first { $0.item == item }
        let queue = store.presence(of: item, in: .queue)
        let playlist = store.presence(of: item, in: .playlist)
        if let entry, store.isWaiting(entry) {
            let state = store.state(of: entry)
            if state == .notFound || state == .failed {
                StateIcon(state: state, serviceName: store.service?.name)
            } else {
                ProgressView().controlSize(.mini)
                    .help(entry.destination == .queue ? "Goes to the queue when found" : "Goes to the playlist when found")
            }
        } else if isPartial(queue) || isPartial(playlist) {
            // A tag for each place: the queue, the playlist, or both. A tag with only a frame and
            // a count when only some tracks of an album are there.
            HStack(spacing: 4) {
                presenceTag("Queue", queue)
                presenceTag("Playlist", playlist)
            }
            .fixedSize()
            .padding(.trailing, 14)
            .help(presenceText(queue: queue, playlist: playlist))
        } else {
            newDot
        }
    }

    /// "✓ Queue" when the item is there, "Queue 3/10" when only some tracks of an album are.
    /// Gray, with a green check mark: red or orange looks like an error.
    @ViewBuilder
    private func presenceTag(_ name: String, _ presence: (count: Int, total: Int)?) -> some View {
        if let presence, presence.count > 0 {
            let isComplete = presence.count == presence.total
            HStack(spacing: 3) {
                if isComplete {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundColor(.green)
                }
                Text(isComplete ? name : "\(name) \(presence.count)/\(presence.total)")
                    .monospacedDigit()
                    .foregroundColor(Look.text.opacity(0.85))
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Look.fill))
        }
    }

    private func isPartial(_ presence: (count: Int, total: Int)?) -> Bool {
        presence.map { $0.count > 0 } ?? false
    }

    /// "In the Deezer queue and the “Streamlet” playlist", "3 of 10 tracks in the Deezer queue"
    private func presenceText(queue: (count: Int, total: Int)?, playlist: (count: Int, total: Int)?) -> String {
        let name = store.service?.name ?? "the service"
        func part(_ presence: (count: Int, total: Int)?, _ place: String) -> String? {
            guard let presence, presence.count > 0 else { return nil }
            return presence.count == presence.total ? "in " + place : "\(presence.count) of \(presence.total) tracks in " + place
        }
        let text = [part(queue, "the \(name) queue"), part(playlist, "the “\(ServicePlaylist.title)” playlist")]
            .compactMap { $0 }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    @ViewBuilder
    private var newDot: some View {
        if isNew {
            Circle().fill(Look.accent).frame(width: 7, height: 7).help("New since you looked last time")
        }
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
        List(selection: Binding<QueuePane?>(get: { pane }, set: { if let value = $0 { pane = value } })) {
            Section {
                row("All New", count: sources.sources.reduce(0) { $0 + store.available($1.newItems).count }, isNew: true, isLoading: sources.loadingID != nil) {
                    Image(systemName: "sparkles")
                }
                .tag(QueuePane.allNew)
            }

            Section("Sources") {
                ForEach(sources.sources) { source in
                    row(source.title ?? source.url.host ?? "", count: store.available(source.newItems).count, isNew: true,
                        isLoading: sources.loadingID == source.id, error: sources.errors[source.id]) {
                        SiteIcon(image: sources.icon(for: source.url)).frame(width: 16, height: 16)
                    }
                    .tag(QueuePane.source(source.id))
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
                Button(action: addSource) {
                    Label("Add Source", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundColor(Look.muted)
            }

            pageSection("Imported Before", pages: importedPages)
            if sources.sources.isEmpty {
                pageSection("Suggestions", pages: suggestions)
            }
        }
        .listStyle(.sidebar)
    }

    private func row<Icon: View>(_ title: String, count: Int, isNew: Bool, isLoading: Bool = false, error: String? = nil,
                                 @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 6) {
            Label { Text(title).lineLimit(1) } icon: { icon() }
            Spacer(minLength: 4)
            if isLoading {
                ProgressView().controlSize(.mini)
            } else if let error {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundColor(Look.muted).help(error)
            } else {
                Count(value: count, isNew: isNew)
            }
        }
    }

    @ViewBuilder
    private func pageSection(_ title: String, pages: [(title: String, url: URL)]) -> some View {
        if !pages.isEmpty {
            Section(title) {
                ForEach(pages, id: \.url) { page in
                    Button {
                        pane = .source(sources.add(page.url, title: page.title))
                    } label: {
                        HStack(spacing: 6) {
                            Label {
                                Text(page.title).lineLimit(1)
                            } icon: {
                                SiteIcon(image: sources.icon(for: page.url)).frame(width: 16, height: 16)
                                    .onAppear { sources.loadIcon(for: page.url) }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Look.muted)
                    .help("Save \(page.url.host ?? "this page") as a source")
                }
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
    @State private var selection = Set<RowID>()

    /// A track of a source, also when a new reading moves it on the page
    private struct RowID: Hashable {
        let source: UUID
        let item: QueueItem
        /// For an item that is on the page more than once
        let occurrence: Int
    }

    private struct Row: Identifiable {
        let id: RowID
        let source: Source
        let candidate: Candidate
    }

    private var shownSources: [Source] {
        if let sourceID { return sources.source(sourceID).map { [$0] } ?? [] }
        return sources.sources.filter { !store.available($0.newItems).isEmpty }
    }

    private func rows(of source: Source) -> [Row] {
        // The id is the track itself: a selection stays right when a new reading of the page
        // adds tracks or when tracks are hidden.
        let items = sourceID == nil ? source.newItems : source.items
        var seen: [QueueItem: Int] = [:]
        return items.compactMap { candidate in
            let occurrence = seen[candidate.item, default: 0]
            seen[candidate.item] = occurrence + 1
            guard !store.isNotFound(candidate) else { return nil }
            return Row(id: RowID(source: source.id, item: candidate.item, occurrence: occurrence), source: source, candidate: candidate)
        }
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
                .contextMenu(forSelectionType: RowID.self) { ids in
                    Button("Enqueue") { add(ids, to: .queue) }
                        .disabled(!store.canSend)
                    if store.canAddToPlaylist {
                        Button("Add to Playlist") { add(ids, to: .playlist) }
                    }
                } primaryAction: { ids in
                    if store.canSend { add(ids, to: .queue) }
                }
            }
            Hairline()
            footer
        }
        .onAppear { showItems() }
        .onChange(of: allRows.map(\.candidate.item)) { _ in
            showItems()
            // Tracks that are gone from the page are not selected any more.
            selection.formIntersection(allRows.map(\.id))
        }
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
            ServiceMenu(store: store)
            if allRows.contains(where: { $0.candidate.item.isAlbum }) {
                AlbumSelectionPicker(store: store)
            }
            Spacer()
            Text(scopeText)
                .font(.system(size: 12))
                .foregroundColor(Look.muted)
            SendButtons(store: store, disabled: targetIDs.isEmpty) { add(targetIDs, to: $0) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The selected tracks; without a selection the new ones; without new ones all of them.
    private var targetIDs: Set<RowID> {
        if !selection.isEmpty { return selection }
        let rows = allRows
        let new = rows.filter { $0.source.isNew($0.candidate.item) }
        return Set((new.isEmpty ? rows : new).map(\.id))
    }

    /// Which tracks the buttons add
    private var scopeText: String {
        if !selection.isEmpty { return "\(selection.count) selected" }
        let new = allRows.filter { $0.source.isNew($0.candidate.item) }.count
        return new > 0 ? "\(new) new" : allRows.isEmpty ? "" : "All \(allRows.count)"
    }

    private func status(of row: Row) -> some View {
        ItemStatus(store: store, item: row.candidate.item, isNew: row.source.isNew(row.candidate.item))
    }

    private func subtitle(of source: Source) -> String {
        var parts = [source.url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""]
        if sources.loadingID == source.id {
            parts.append("Reading…")
        } else if let date = source.loadedAt {
            parts.append("Read " + RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date()))
        }
        let new = store.available(source.newItems).count
        if new > 0 { parts.append("\(new) new") }
        return parts.joined(separator: " · ")
    }

    private var allNewSubtitle: String {
        let count = allRows.count
        let from = shownSources.count
        guard count > 0 else { return sources.loadingID != nil ? "Reading the sources…" : "From \(sources.sources.count) sources" }
        return "\(count) new from \(from) \(from == 1 ? "source" : "sources")"
    }

    /// Adds tracks to the queue or the playlist in page order, each source with its own origin.
    private func add(_ ids: Set<RowID>, to destination: Destination) {
        for source in shownSources {
            let chosen = rows(of: source).filter { ids.contains($0.id) }.map(\.candidate)
            guard !chosen.isEmpty else { continue }
            store.add(chosen, from: Origin(pageURL: source.url, pageTitle: source.title), to: destination)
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
