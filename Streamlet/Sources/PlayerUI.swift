import AppKit
import SwiftUI
import StreamletFeeds

// Building blocks that the player panel, the miniplayer and the notch share.

/// The cover of the current track. Shows the video picture instead when one is given.
struct CoverView: View {
    @ObservedObject var playerState: PlayerState
    var cornerRadius: CGFloat = 8
    var videoFrame: NSImage? = nil

    var body: some View {
        ZStack {
            if let videoFrame {
                Image(nsImage: videoFrame)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let artwork = playerState.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                // No cover: a soft gradient in the accent colors
                LinearGradient(
                    colors: [playerState.palette.accent2Color.opacity(0.55), playerState.palette.accentColor.opacity(0.35)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                )
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .animation(.easeInOut(duration: 0.25), value: playerState.artwork)
    }
}

/// The round play/pause button in the accent color.
struct AccentPlayButton: View {
    @ObservedObject var playerState: PlayerState
    var size: CGFloat = 40
    @State private var isPressed = false

    var body: some View {
        Button(action: { playerState.togglePlayPause() }) {
            ZStack {
                Circle()
                    .fill(playerState.palette.accentColor)
                    .shadow(color: playerState.palette.accentColor.opacity(0.55), radius: size * 0.25, y: size * 0.1)
                Image(systemName: playerState.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundColor(Color(white: 0.07))
                    .offset(x: playerState.isPlaying ? 0 : size * 0.04)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .help(playerState.isPlaying ? "Pause" : "Play")
        .accessibilityLabel(playerState.isPlaying ? "Pause" : "Play")
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A plain icon button with a soft hover background.
struct IconButton: View {
    let systemName: String
    var size: CGFloat = 15
    var isDim = false
    var isActive = false
    var help: String = ""
    var tint: Color = Theme.text
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(isActive ? tint : (isDim ? Theme.secondaryText : Theme.text))
                .opacity(isHovering ? 1 : (isDim && !isActive ? 0.75 : 0.9))
                .frame(width: size * 1.9, height: size * 1.9)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(isHovering ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The progress of the track as a thin line in the accent gradient. Click or drag to seek.
struct ProgressLine: View {
    @ObservedObject var playerState: PlayerState
    var height: CGFloat = 3
    var glow = true
    var seekable = true
    var rounded = true

    var body: some View {
        GeometryReader { geometry in
            let shape = RoundedRectangle(cornerRadius: rounded ? height / 2 : 0)
            ZStack(alignment: .leading) {
                shape.fill(Theme.track)
                shape
                    .fill(LinearGradient(
                        colors: [playerState.palette.accent2Color, playerState.palette.accentColor],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(width: geometry.size.width * playerState.progress)
                    .shadow(color: glow ? playerState.palette.accentColor.opacity(0.7) : .clear, radius: glow ? 4 : 0)
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard seekable, playerState.canSeek, geometry.size.width > 0 else { return }
                        let fraction = min(max(drag.location.x / geometry.size.width, 0), 1)
                        playerState.seek(to: fraction * playerState.duration)
                    }
            )
        }
        .animation(.linear(duration: 0.25), value: playerState.progress)
    }
}

/// Elapsed time on the left, remaining time on the right.
struct TimeRow: View {
    @ObservedObject var playerState: PlayerState
    var fontSize: CGFloat = 11

    var body: some View {
        HStack {
            Text(playerState.currentTimeFormatted)
            Spacer()
            Text(playerState.duration > 0
                 ? "-" + PlayerState.formatTime(playerState.duration - playerState.currentTime)
                 : "--:--")
        }
        .font(.system(size: fontSize, design: .monospaced))
        .foregroundColor(Theme.secondaryText)
    }
}

/// A small label with the service name and a dot in the service color. Opens the web player.
struct ServiceBadge: View {
    @ObservedObject var playerState: PlayerState
    var action: (() -> Void)? = nil
    @State private var isHovering = false

    var body: some View {
        if let name = playerState.serviceName {
            Button(action: { action?() }) {
                HStack(spacing: 5) {
                    if let icon = playerState.serviceIcon {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 11, height: 11)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5))
                    } else {
                        Circle()
                            .fill(playerState.palette.accentColor)
                            .frame(width: 7, height: 7)
                    }
                    Text(name)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(isHovering ? Theme.text : Theme.secondaryText)
                .padding(.leading, 6)
                .padding(.trailing, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(isHovering ? 0.11 : 0.06)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .help("Open \(name)")
            .fixedSize()
        }
    }
}

/// Title and artist, left-aligned.
struct TrackText: View {
    @ObservedObject var playerState: PlayerState
    var titleSize: CGFloat = 15
    var artistSize: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(playerState.hasTrack ? playerState.currentTrack.title : "Nothing playing")
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundColor(Theme.text)
            Text(playerState.hasTrack ? playerState.currentTrack.artist : (playerState.serviceName ?? "Choose a service"))
                .font(.system(size: artistSize))
                .foregroundColor(Theme.secondaryText)
            if playerState.hasTrack {
                ConcertHint(size: artistSize - 0.5, color: playerState.palette.accentColor)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// The next concert in the city of the user of the artist that plays now, for example
/// "Fri, 19 Mar · Hafenklang". Nothing when the artist does not play there soon.
struct ConcertHint: View {
    @ObservedObject private var concerts = ConcertStore.shared
    var size: CGFloat = 11
    /// The accent color of the track that plays
    var color: Color = Theme.text

    var body: some View {
        if let concert = concerts.nextPlayingConcert {
            HStack(spacing: 4) {
                Image(systemName: "ticket.fill")
                    .font(.system(size: size - 1))
                Text(Self.text(for: concert, more: concerts.playingConcerts.count - 1))
                    .font(.system(size: size, weight: .medium))
            }
            .foregroundColor(color)
            .padding(.top, 1)
            .help(concerts.playingConcerts.map { "\($0.name): \($0.day) · \($0.venue)" }.joined(separator: "\n"))
        }
    }

    static func text(for concert: Concert, more: Int) -> String {
        var text = concert.day == ConcertStore.today ? "Today"
            : Concert.date(of: concert.day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? concert.day
        if !concert.venue.isEmpty { text += " · \(concert.venue)" }
        if more > 0 { text += " +\(more)" }
        return text
    }
}

/// Text that scrolls slowly from right to left when it is wider than its space.
/// Without `pause` it scrolls all the time. With `pause` it waits that many seconds
/// at the start, scrolls through once, and waits again.
struct MarqueeText: View {
    let text: String
    var font: Font = .system(size: 12, weight: .semibold)
    var color: Color = .white
    var pointsPerSecond: CGFloat = 28
    var pause: Double? = nil

    @State private var textWidth: CGFloat = 0
    @State private var start = Date()
    /// Only used with `pause`: true during a pass.
    @State private var moving = false

    private static let gap: CGFloat = 32

    var body: some View {
        GeometryReader { geometry in
            let overflow = textWidth > geometry.size.width
            let active = overflow && (pause == nil || moving)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { context in
                let elapsed = CGFloat(context.date.timeIntervalSince(start))
                let cycle = textWidth + Self.gap
                let distance = elapsed * pointsPerSecond
                let offset: CGFloat = !active ? 0
                    : pause == nil ? -distance.truncatingRemainder(dividingBy: max(cycle, 1))
                    : -min(distance, cycle)
                HStack(spacing: Self.gap) {
                    label
                    if overflow { label }
                }
                .offset(x: offset)
                // A GeometryReader puts its content at the top: the text is centered in the height.
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            }
            .clipped()
            .mask(
                LinearGradient(
                    stops: overflow
                        ? [.init(color: active ? .clear : .black, location: 0), .init(color: .black, location: 0.06),
                           .init(color: .black, location: 0.94), .init(color: .clear, location: 1)]
                        : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                    startPoint: .leading, endPoint: .trailing)
            )
            .task(id: "\(text)|\(overflow)") {
                guard let pause, overflow else { return }
                await runPasses(pause: pause)
            }
        }
        .onChange(of: text) { _ in start = Date() }
    }

    /// Waits, scrolls through once (until the repeated text is at the start), and waits again.
    private func runPasses(pause: Double) async {
        moving = false
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                start = Date()
                moving = true
                let duration = Double((textWidth + Self.gap) / pointsPerSecond)
                try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                moving = false
            } catch {
                moving = false
                return
            }
        }
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize()
            .background(GeometryReader { proxy in
                Color.clear.preference(key: MarqueeWidthKey.self, value: proxy.size.width)
            })
            .onPreferenceChange(MarqueeWidthKey.self) { textWidth = $0 }
    }
}

private struct MarqueeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A small level display. The page does not give the real audio levels (most services
/// protect their audio), so the bars move in a calm pattern while music plays.
struct LevelBars: View {
    @ObservedObject var playerState: PlayerState
    var barCount = 7
    var barWidth: CGFloat = 2.5
    var spacing: CGFloat = 2
    var maxHeight: CGFloat = 16
    /// Bars in the color of the text, for example in the menu bar.
    var monochrome = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: !playerState.isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(0..<barCount, id: \.self) { i in
                    RoundedRectangle(cornerRadius: barWidth / 2)
                        .fill(monochrome
                            ? AnyShapeStyle(Color.primary)
                            : AnyShapeStyle(LinearGradient(
                                colors: [playerState.palette.accent2Color, playerState.palette.accentColor],
                                startPoint: .bottom, endPoint: .top)))
                        .frame(width: barWidth, height: height(for: i, at: t))
                }
            }
            .frame(height: maxHeight, alignment: .bottom)
            .animation(.easeOut(duration: 0.12), value: t)
        }
    }

    private func height(for index: Int, at t: TimeInterval) -> CGFloat {
        guard playerState.isPlaying else { return 3 }
        let i = Double(index)
        // Sum of sine waves with different speeds per bar: no two bars move the same way.
        let wave = sin(t * (5.1 + i * 0.7) + i * 1.9) * 0.5
            + sin(t * (2.3 + i * 0.37) + i) * 0.3
            + sin(t * 8.7 + i * 2.6) * 0.2
        let center = 1 - abs(i - Double(barCount - 1) / 2) / Double(barCount) * 0.8
        let level = (wave * 0.5 + 0.5) * center
        return max(3, CGFloat(level) * maxHeight)
    }
}
