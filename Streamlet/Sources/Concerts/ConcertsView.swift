import AppKit
import StreamletFeeds
import SwiftUI

/// Black and white, like the import window. The pictures of the artists bring the color.
enum ConcertsLook {
    static let background = Theme.panel
    static let text = Theme.text
    static let secondary = Theme.text.opacity(0.62)
    static let tertiary = Theme.text.opacity(0.42)
    static let fill = Color.white.opacity(0.08)
    static let hover = Color.white.opacity(0.045)
    static let hairline = Color.white.opacity(0.07)
    static let danger = Color(red: 1.0, green: 0.604, blue: 0.561)
}

private typealias Look = ConcertsLook

/// The coming concerts in the city of the user, in date order.
struct ConcertsView: View {
    @ObservedObject var store: ConcertStore
    @AppStorage("concertsMatchesOnly") private var matchesOnly = false

    var body: some View {
        ZStack {
            Look.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                    .padding(.leading, 84)
                    .padding(.trailing, 14)
                    .frame(height: 52)
                Rectangle().fill(Look.hairline).frame(height: 1)
                if store.city == nil {
                    CityChooser(store: store)
                } else {
                    list
                }
                footer
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .foregroundColor(Look.text)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .frame(minWidth: 560, minHeight: 420)
        .onAppear { store.refreshIfStale() }
        .sheet(isPresented: $store.showsSources) {
            ConcertSourcesView(store: store) { store.showsSources = false }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Text("Concerts")
                .font(.system(size: 15, weight: .semibold))
            if store.city != nil {
                cityMenu
            }
            Spacer(minLength: 8)
            if store.city != nil, store.taste != nil {
                Segments(selection: $matchesOnly)
            }
            SourcesButton { store.showsSources = true }
        }
    }

    private var cityMenu: some View {
        Menu {
            ForEach(store.cities.prefix(40), id: \.name) { city in
                Button("\(city.name)  \(city.count)") { store.city = city.name }
            }
        } label: {
            Text(store.city ?? "")
                .font(.system(size: 15, weight: .regular))
                .foregroundColor(Look.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .focusable(false)
        .help("Your city")
    }

    // MARK: List

    private var isRanked: Bool { matchesOnly && store.taste != nil }

    /// All: the concerts in date order. For You: the concerts that the user can like, the
    /// most likely first.
    private var concerts: [Concert] {
        isRanked ? store.ranked : store.visibleInCity
    }

    private var list: some View {
        let concerts = self.concerts
        let months = Dictionary(grouping: concerts) { String($0.day.prefix(7)) }
        let playing = Set(store.playingConcerts.map(\.id))
        return Group {
            if concerts.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if case .readingSource = store.activity {
                        ProgressView().controlSize(.small)
                        Text("Reading the concert sources…")
                    } else {
                        Text(!matchesOnly ? "No concerts in \(store.city ?? "")." : "No concerts match.")
                    }
                    Spacer()
                }
                .font(.system(size: 13))
                .foregroundColor(Look.secondary)
                .frame(maxWidth: .infinity)
            } else if isRanked {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        RankedHeader(count: concerts.count, isStarting: store.startingPlay?.id == "all") {
                            store.play(concerts, perArtist: 2, request: "all")
                        }
                        ForEach(concerts) { concert in
                            row(concert, isPlaying: playing.contains(concert.id), showsDate: true, showsMonth: true)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .ignoresSafeArea(.container, edges: .top)
                .clipped()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(months.keys.sorted(), id: \.self) { month in
                            let items = months[month] ?? []
                            Section {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, concert in
                                    let isFirstOfDay = index == 0 || items[index - 1].day != concert.day
                                    row(concert, isPlaying: playing.contains(concert.id), showsDate: isFirstOfDay, showsMonth: false)
                                        .padding(.top, isFirstOfDay && index > 0 ? 10 : 0)
                                }
                            } header: {
                                MonthHeader(month: month)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
                // The window has no title bar of its own: the list starts below the header.
                .ignoresSafeArea(.container, edges: .top)
                .clipped()
            }
        }
    }

    private func row(_ concert: Concert, isPlaying: Bool, showsDate: Bool, showsMonth: Bool) -> some View {
        ConcertRow(concert: concert,
                   picture: store.pictures[concert.id],
                   genre: store.genres[concert.id],
                   match: store.matches[concert.id],
                   isPlaying: isPlaying,
                   showsDate: showsDate,
                   showsMonth: showsMonth,
                   isStarting: store.startingPlay?.id == concert.id,
                   play: store.canPlay(concert) ? { store.play([concert], perArtist: 5, request: concert.id) } : nil)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 7) {
            if let starting = store.startingPlay {
                ProgressView().controlSize(.mini)
                Text("Starting the tracks in \(starting.service.name)…")
            } else if let error = store.playError {
                Image(systemName: "exclamationmark.triangle").foregroundColor(Look.danger)
                Text(error)
            } else {
                switch store.activity {
                case .readingSource(_, let name, let done, let total):
                    ProgressView().controlSize(.mini)
                    Text(total > 0 ? "Reading \(name)… \(done) of \(total)" : "Reading \(name)…")
                case .readingTaste:
                    ProgressView().controlSize(.mini)
                    Text("Reading your favorites…")
                case .findingArtists(let done, let total):
                    ProgressView().controlSize(.mini)
                    Text("Finding the artists in Deezer… \(done) of \(total)")
                case nil:
                    if let error = store.error {
                        Image(systemName: "exclamationmark.triangle").foregroundColor(Look.danger)
                        Text(error)
                    } else if let loadedAt = store.loadedAt {
                        Text(statusText(loadedAt))
                    }
                }
            }
            Spacer()
            Button("Read Again") { store.refresh() }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(store.activity != nil)
        }
        .font(.system(size: 11))
        .foregroundColor(Look.tertiary)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 28)
        .overlay(alignment: .top) { Rectangle().fill(Look.hairline).frame(height: 1) }
    }

    private func statusText(_ loadedAt: Date) -> String {
        let sources = store.sources.filter(\.isEnabled)
        var text = sources.count == 1 ? sources[0].name : "\(sources.count) sources"
        text += " · read \(loadedAt.formatted(.relative(presentation: .named)))"
        let failed = sources.filter { store.readings[$0.id]?.error != nil }.count
        if failed > 0 { text += failed == 1 ? " · 1 source failed" : " · \(failed) sources failed" }
        if store.taste == nil { text += " · sign in to Deezer or Spotify to see which concerts you can like" }
        return text
    }
}

// MARK: - Parts

private struct MonthHeader: View {
    let month: String

    var body: some View {
        let date = Concert.date(of: month + "-01")
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(date?.formatted(.dateTime.month(.wide)) ?? month)
                .font(.system(size: 20, weight: .bold))
            if let date, Calendar.current.component(.year, from: date) != Calendar.current.component(.year, from: Date()) {
                Text(date.formatted(.dateTime.year()))
                    .font(.system(size: 20, weight: .regular))
                    .foregroundColor(Look.tertiary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.background)
    }
}

/// One concert: the day at the left (only for the first concert of the day), the picture
/// of the artist, then the name, the venue and why the user can like it.
private struct ConcertRow: View {
    let concert: Concert
    let picture: URL?
    let genre: String?
    let match: ConcertMatch?
    let isPlaying: Bool
    let showsDate: Bool
    let showsMonth: Bool
    /// The tracks of the artist start now
    let isStarting: Bool
    /// Plays the most played tracks of the artist, nil when Deezer has none
    let play: (() -> Void)?
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            DayLabel(day: concert.day, showsMonth: showsMonth)
                .opacity(showsDate ? 1 : 0)
                .frame(width: 38)

            ArtistPicture(url: picture)
                .frame(width: 52, height: 52)
                .overlay {
                    if isStarting {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.45))
                            ProgressView().controlSize(.small)
                        }
                        .help("The tracks start")
                    } else if let play, isHovering {
                        Button(action: play) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.45))
                                Image(systemName: "play.fill")
                                    .font(.system(size: 18))
                                    .foregroundColor(.white)
                            }
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Play the most played tracks of the artist")
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(concert.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .strikethrough(concert.isCanceled)
                    if isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .help("You listen to this artist now")
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundColor(Look.secondary)
                if let match {
                    MatchLabel(match: match)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let genre {
                Text(genre)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Look.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    .fixedSize()
            }
            if let link = concert.link, isHovering {
                IconButton(systemName: "arrow.up.right", size: 11, isDim: true, help: "Open on \(link.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "the web")") {
                    NSWorkspace.shared.open(link)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isPlaying ? Color.white.opacity(0.07) : (isHovering ? Look.hover : .clear))
        )
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { play?() }
        .opacity(concert.isCanceled ? 0.45 : 1)
    }

    /// "Islandman, Abarra u. a. · Knust · until 13 Feb"
    private var subtitle: String {
        var parts: [String] = []
        if let lineup = concert.lineup { parts.append(lineup) }
        if !concert.venue.isEmpty { parts.append(concert.venue) }
        if let lastDay = concert.lastDay, let end = Concert.date(of: lastDay) {
            parts.append("until \(end.formatted(.dateTime.day().month(.abbreviated)))")
        }
        if concert.isCanceled { parts.append("Canceled") }
        return parts.joined(separator: " · ")
    }
}

/// Above the ranked list: how many concerts, and a button to play them all
private struct RankedHeader: View {
    let count: Int
    let isStarting: Bool
    let playAll: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("For You")
                    .font(.system(size: 20, weight: .bold))
                Text(count == 1 ? "1 concert, the best match first" : "\(count) concerts, the best matches first")
                    .font(.system(size: 12.5))
                    .foregroundColor(Look.secondary)
            }
            Spacer()
            Button(action: playAll) {
                HStack(spacing: 6) {
                    if isStarting {
                        ProgressView().controlSize(.mini).colorScheme(.light)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text("Play All")
                }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Play two tracks of each artist, the best match first")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }
}

/// "THU" over "10"
private struct DayLabel: View {
    let day: String
    var showsMonth = false

    var body: some View {
        let date = Concert.date(of: day)
        let isToday = day == ConcertStore.today
        VStack(spacing: 0) {
            Text(isToday ? "Today" : date?.formatted(.dateTime.weekday(.abbreviated)) ?? "")
                .font(.system(size: 10, weight: .semibold))
                .textCase(.uppercase)
                .foregroundColor(isToday ? Look.text : Look.tertiary)
            Text(date?.formatted(.dateTime.day()) ?? "")
                .font(.system(size: 21, weight: .medium))
                .monospacedDigit()
            if showsMonth {
                Text(date?.formatted(.dateTime.month(.abbreviated)) ?? "")
                    .font(.system(size: 10, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundColor(Look.tertiary)
            }
        }
    }
}

/// Why the user can like a concert: "4 of your favorite songs" or "Similar to Sault, Monophonics"
private struct MatchLabel: View {
    let match: ConcertMatch

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: match.isFavorite ? "heart.fill" : "arrow.triangle.branch")
                .font(.system(size: 9.5, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundColor(match.isFavorite ? Look.text.opacity(0.9) : Look.tertiary)
        .help(help)
    }

    private var text: String {
        switch match {
        case .favorite(_, let songs, let isFavorite):
            if songs > 0 { return songs == 1 ? "1 of your favorite songs" : "\(songs) of your favorite songs" }
            return isFavorite ? "One of your favorite artists" : "In your favorites"
        case .similar(let names, _):
            return "Similar to " + names.prefix(2).joined(separator: ", ")
        }
    }

    private var help: String {
        if case .similar(let names, _) = match { return "Deezer finds this artist related to " + names.joined(separator: ", ") }
        return ""
    }
}

/// The picture of the artist from Deezer. Without one, a calm field with a symbol.
private struct ArtistPicture: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.mic")
                    .font(.system(size: 17, weight: .light))
                    .foregroundColor(Look.tertiary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .task(id: url) { image = await ImageCache.shared.image(for: url) }
    }
}

/// Pictures stay in memory while Streamlet runs: the list makes its rows again when it scrolls.
@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSURL, NSImage>()
    private var running: [URL: Task<NSImage?, Never>] = [:]

    func image(for url: URL?) async -> NSImage? {
        guard let url else { return nil }
        if let image = cache.object(forKey: url as NSURL) { return image }
        if let task = running[url] { return await task.value }
        let task = Task<NSImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return NSImage(data: data)
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

/// "All" and "For You" side by side; the selected one white
private struct Segments: View {
    @Binding var selection: Bool

    var body: some View {
        HStack(spacing: 2) {
            segment("All", selected: !selection) { selection = false }
            segment("For You", selected: selection) { selection = true }
        }
        .padding(2)
        .background(Capsule().fill(Look.fill))
        .fixedSize()
        .help("For You: concerts of artists that you like, or that Deezer finds similar to them")
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(selected ? .black : Look.secondary)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Capsule().fill(selected ? Color.white : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // No focus ring: the white segment shows the selection.
        .focusable(false)
    }
}

/// Opens the list of the pages where Streamlet reads concerts.
private struct SourcesButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Sources")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(isHovering ? Look.text : Look.secondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Look.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering = $0 }
        .help("The pages where Streamlet reads concerts")
    }
}

/// The first view: the user selects a city. The cities with the most concerts come first.
private struct CityChooser: View {
    @ObservedObject var store: ConcertStore

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Where do you go to concerts?")
                .font(.system(size: 20, weight: .bold))
            Text("Streamlet shows the coming concerts of this city, and tells you in the player\nwhen an artist that you listen to plays there soon.")
                .font(.system(size: 13))
                .foregroundColor(Look.secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)
            if store.cities.isEmpty {
                if store.activity != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Read the Concert Calendar") { store.refresh() }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                    ForEach(store.cities.prefix(16), id: \.name) { city in
                        Button { store.city = city.name } label: {
                            HStack(spacing: 5) {
                                Text(city.name).lineLimit(1)
                                Text("\(city.count)").foregroundColor(Look.tertiary)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(Capsule().fill(Look.fill))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 460)
            }
            Button { store.showsSources = true } label: {
                Text("Your city is not here? Add the programme of a venue.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Look.secondary)
                    .underline()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .padding(.top, 6)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
