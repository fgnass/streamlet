import AppKit
import StreamletFeeds
import SwiftUI

private enum Look {
    static let background = Theme.panel
    static let text = Theme.text
    static let muted = Theme.secondaryText
    static let fill = Color.white.opacity(0.08)
    static let hover = Color.white.opacity(0.05)
    static let accent = Palette.fallback.accentColor
    static let danger = Color(red: 1.0, green: 0.604, blue: 0.561)
}

/// The coming concerts in the city of the user, in date order.
struct ConcertsView: View {
    @ObservedObject var store: ConcertStore
    @State private var filter = ""
    @AppStorage("concertsMatchesOnly") private var matchesOnly = false
    @FocusState private var filterFocused: Bool

    var body: some View {
        ZStack {
            Look.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                    .padding(.leading, 84)
                    .padding(.trailing, 16)
                    .frame(height: 52)
                Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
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
        .tint(Look.accent)
        .frame(minWidth: 520, minHeight: 400)
        .onAppear { store.refreshIfStale() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("Concerts")
                .font(.system(size: 15, weight: .semibold))
            if store.city != nil {
                cityMenu
            }
            Spacer(minLength: 8)
            if store.city != nil, store.taste != nil {
                Button { matchesOnly.toggle() } label: {
                    Label("For You", systemImage: "heart.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .foregroundColor(matchesOnly ? .black : Look.text)
                        .background(Capsule().fill(matchesOnly ? Look.accent : Look.fill))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Only concerts of artists that you like, or that Deezer finds similar to them")
            }
            if store.city != nil {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Look.muted)
                    TextField("Filter", text: $filter,
                              prompt: Text("Artist or venue").foregroundColor(Look.text.opacity(0.45)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($filterFocused)
                    if !filter.isEmpty {
                        Button { filter = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(Look.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .frame(width: 200, height: 28)
                .background(Capsule().fill(Look.fill))
            }
        }
    }

    private var cityMenu: some View {
        Menu {
            ForEach(store.cities.prefix(40), id: \.name) { city in
                Button("\(city.name) (\(city.count))") { store.city = city.name }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "mappin.and.ellipse")
                Text(store.city ?? "")
            }
            .font(.system(size: 12.5, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Your city")
    }

    // MARK: List

    private var concerts: [Concert] {
        var all = store.upcomingInCity
        if matchesOnly && store.taste != nil {
            all = all.filter { store.matches[$0.id] != nil }
        }
        let words = filter.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        return all.filter { concert in
            words.allSatisfy { concert.name.localizedCaseInsensitiveContains($0) || concert.venue.localizedCaseInsensitiveContains($0) }
        }
    }

    private var list: some View {
        let concerts = self.concerts
        let months = Dictionary(grouping: concerts) { String($0.day.prefix(7)) }
        let playing = Set(store.playingConcerts.map(\.id))
        return Group {
            if concerts.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    if store.activity == .readingConcerts {
                        ProgressView().controlSize(.small)
                        Text("Reading the concert calendar…").foregroundColor(Look.muted)
                    } else {
                        Text(filter.isEmpty && !matchesOnly ? "No concerts in \(store.city ?? "")." : "No concerts match.")
                            .foregroundColor(Look.muted)
                    }
                    Spacer()
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(months.keys.sorted(), id: \.self) { month in
                            Section {
                                ForEach(months[month] ?? []) { concert in
                                    ConcertRow(concert: concert, match: store.matches[concert.id], isPlaying: playing.contains(concert.id))
                                }
                            } header: {
                                Text(Self.monthTitle(month))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Look.muted)
                                    .textCase(.uppercase)
                                    .padding(.horizontal, 20)
                                    .padding(.top, 14)
                                    .padding(.bottom, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Look.background)
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
                // The window has no title bar of its own: the list starts below the header.
                .ignoresSafeArea(.container, edges: .top)
                .clipped()
            }
        }
    }

    private static func monthTitle(_ month: String) -> String {
        guard let date = Concert.date(of: month + "-01") else { return month }
        return date.formatted(.dateTime.month(.wide).year())
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            switch store.activity {
            case .readingConcerts:
                ProgressView().controlSize(.mini)
                Text("Reading Byte FM…")
            case .readingTaste:
                ProgressView().controlSize(.mini)
                Text("Reading your Deezer favorites…")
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
            Spacer()
            Button("Read Again") { store.refresh() }
                .buttonStyle(.plain)
                .foregroundColor(Look.muted)
                .disabled(store.activity != nil)
        }
        .font(.system(size: 11.5))
        .foregroundColor(Look.muted)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(Color.black.opacity(0.15))
    }

    private func statusText(_ loadedAt: Date) -> String {
        var text = "Byte FM, read \(loadedAt.formatted(.relative(presentation: .named)))"
        if let taste = store.taste {
            text += " · compared with \(taste.artists.count) artists of your Deezer favorites"
        } else {
            text += " · sign in to Deezer to compare with your favorites"
        }
        return text
    }
}

/// One concert: the date at the left, the artist and the venue next to it.
private struct ConcertRow: View {
    let concert: Concert
    let match: ConcertMatch?
    let isPlaying: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(weekday)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(isToday ? Look.accent : Look.muted)
                    .textCase(.uppercase)
                Text(dayAndMonth)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .frame(width: 62, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(concert.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .strikethrough(concert.isCanceled)
                        .lineLimit(1)
                    if isPlaying {
                        Label("Playing now", systemImage: "waveform")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Look.accent)
                            .labelStyle(.titleAndIcon)
                    }
                }
                Text(venueText)
                    .font(.system(size: 12))
                    .foregroundColor(Look.muted)
                    .lineLimit(1)
                if let match {
                    MatchLabel(match: match)
                }
            }
            Spacer(minLength: 8)
            if let link = concert.link, isHovering {
                IconButton(systemName: "arrow.up.right", size: 11, isDim: true, help: "Open on byte.fm") {
                    NSWorkspace.shared.open(link)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(isPlaying ? Look.accent.opacity(0.12) : (isHovering ? Look.hover : .clear))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .opacity(concert.isCanceled ? 0.5 : 1)
    }

    private var date: Date? { Concert.date(of: concert.day) }
    private var isToday: Bool { concert.day == ConcertStore.today }

    private var weekday: String {
        if isToday { return "Today" }
        return date?.formatted(.dateTime.weekday(.abbreviated)) ?? ""
    }

    private var dayAndMonth: String {
        date?.formatted(.dateTime.day().month(.abbreviated)) ?? concert.day
    }

    private var venueText: String {
        var text = concert.venue
        if let lastDay = concert.lastDay, let end = Concert.date(of: lastDay) {
            text += " · until \(end.formatted(.dateTime.day().month(.abbreviated)))"
        }
        if concert.isCanceled { text += " · Canceled" }
        return text
    }
}

/// The first view: the user selects a city. The cities with the most concerts come first.
private struct CityChooser: View {
    @ObservedObject var store: ConcertStore

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.mic")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(Look.muted)
            Text("Where do you go to concerts?")
                .font(.system(size: 16, weight: .semibold))
            Text("Streamlet shows the coming concerts of this city, and tells you in the player\nwhen an artist that you listen to plays there soon.")
                .font(.system(size: 12.5))
                .foregroundColor(Look.muted)
                .multilineTextAlignment(.center)
            if store.cities.isEmpty {
                if store.activity != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Read the Concert Calendar") { store.refresh() }
                }
            } else {
                FlowButtons(cities: Array(store.cities.prefix(16))) { store.city = $0 }
                    .frame(maxWidth: 460)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

private struct FlowButtons: View {
    let cities: [(name: String, count: Int)]
    let choose: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
            ForEach(cities, id: \.name) { city in
                Button { choose(city.name) } label: {
                    HStack(spacing: 4) {
                        Text(city.name).lineLimit(1)
                        Text("\(city.count)").foregroundColor(Look.muted)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(Capsule().fill(Look.fill))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Why the user can like a concert: "12 favorite songs" or "Similar to A, B"
private struct MatchLabel: View {
    let match: ConcertMatch

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: match.isFavorite ? "heart.fill" : "sparkles")
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundColor(match.isFavorite ? Look.accent : Look.text.opacity(0.8))
        .lineLimit(1)
        .help(help)
    }

    private var text: String { Self.text(for: match) }

    static func text(for match: ConcertMatch) -> String {
        switch match {
        case .favorite(_, let songs, let isFavorite):
            if songs > 0 { return songs == 1 ? "1 favorite song" : "\(songs) favorite songs" }
            return isFavorite ? "Favorite artist" : "In your favorites"
        case .similar(let names, _):
            let shown = names.prefix(3).joined(separator: ", ")
            return names.count > 3 ? "Similar to \(shown) +\(names.count - 3)" : "Similar to \(shown)"
        }
    }

    private var help: String {
        if case .similar(let names, _) = match { return "Deezer finds this artist related to " + names.joined(separator: ", ") }
        return ""
    }
}
