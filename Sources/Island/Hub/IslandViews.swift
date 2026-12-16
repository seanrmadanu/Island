import AppKit
import SwiftUI

// MARK: - Shape

/// The island outline: flush with the top edge, small outward flares where it meets the top (like
/// the notch itself), and continuous ("squircle") bottom corners like Apple's. Sized by its frame, so SwiftUI
/// animates it for free.
struct IslandShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        guard h > 0.5 else { return Path() }
        let x0 = rect.minX, x1 = rect.maxX
        let top = rect.minY
        let flare = min(8, h / 3)
        let radius = max(0, min(h > 60 ? IslandMetrics.corner : 10, (h - flare) * 0.6, w / 2))
        // A continuous rounded rectangle reaching above the top edge, so only its bottom corners show...
        let body = Path(roundedRect: CGRect(x: x0, y: top - 3 * radius - 1, width: w, height: h + 3 * radius + 1),
                        cornerRadius: radius, style: .continuous)
        // ...plus the two little flares that blend into the menu bar.
        var flares = Path()
        flares.move(to: CGPoint(x: x0 - flare, y: top))
        flares.addQuadCurve(to: CGPoint(x: x0, y: top + flare), control: CGPoint(x: x0, y: top))
        flares.addLine(to: CGPoint(x: x0 + 1, y: top + flare))
        flares.addLine(to: CGPoint(x: x0 + 1, y: top))
        flares.closeSubpath()
        flares.move(to: CGPoint(x: x1 + flare, y: top))
        flares.addQuadCurve(to: CGPoint(x: x1, y: top + flare), control: CGPoint(x: x1, y: top))
        flares.addLine(to: CGPoint(x: x1 - 1, y: top + flare))
        flares.addLine(to: CGPoint(x: x1 - 1, y: top))
        flares.closeSubpath()
        return body.union(flares).intersection(Path(CGRect(x: x0 - flare, y: top, width: w + 2 * flare, height: h)))
    }
}

/// The Home page's columns: the clock column and the media column are fixed, the Active column takes the rest.
enum HomeLayout {
    static let sideColumn: CGFloat = 150
    static let mediaColumn: CGFloat = 230
    /// The gap between a column and the divider beside it.
    static let gutter: CGFloat = 14
}

/// A content card inside the island: its corners run parallel to the island's own.
struct IslandCard: Shape {
    var radius: CGFloat = IslandMetrics.cardRadius
    func path(in rect: CGRect) -> Path { Path(roundedRect: rect, cornerRadius: radius, style: .continuous) }
}

/// A full-height line between two columns.
struct ColumnDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1) }
}

// MARK: - Root

enum IslandContent {
    /// Opening: a little bounce, like the iPhone's island. Closing: no bounce, so it doesn't seem to hesitate.
    static let open = Animation.spring(response: 0.42, dampingFraction: 0.76)
    static let close = Animation.spring(response: 0.38, dampingFraction: 0.95)

    /// The content grows out of the notch together with the island: it starts small at the top edge, soft and
    /// faint, and settles on the same spring as the shape, so text and controls ride along as it opens rather than
    /// popping in at the end. On the way out it shrinks back into the notch quickly, ahead of the shape.
    static let transition = AnyTransition.asymmetric(
        insertion: .modifier(active: Reveal(shown: 0), identity: Reveal(shown: 1))
            .animation(.spring(response: 0.44, dampingFraction: 0.82)),
        removal: .modifier(active: Reveal(shown: 0), identity: Reveal(shown: 1))
            .animation(.easeIn(duration: 0.14)))

    /// 0 = tucked into the notch, 1 = in place.
    struct Reveal: ViewModifier {
        var shown: Double
        func body(content: Content) -> some View {
            content
                .scaleEffect(0.78 + 0.22 * shown, anchor: .top)
                .blur(radius: max(0, 1 - shown) * 10)
                .opacity(min(1, max(0, shown * 1.4 - 0.15)))
        }
    }
}

struct IslandRootView: View {
    @ObservedObject var hub: IslandHub
    @ObservedObject var volumes: AppVolumes
    @ObservedObject var nowPlaying: NowPlaying
    let metrics: IslandMetrics

    var body: some View {
        let display = hub.display
        let mediaCount = MediaItem.list(sources: volumes.sources, tracks: nowPlaying.tracks).count
        let size = metrics.size(for: display, media: mediaCount, gifRow: hub.gifs.showsRow, tools: hub.tools.count,
                                wideAlert: hub.alert?.breadcrumb.isEmpty == false, notes: hub.events.count)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandShape()
                    .fill(Color.black)
                    .shadow(color: .black.opacity(display == .collapsed || display == .compact ? 0 : 0.4), radius: 14, y: 4)
                content(display)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipShape(IslandShape())
            }
            .frame(width: size.width, height: size.height)
            .opacity(!metrics.hasNotch && display == .collapsed ? 0 : 1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(display == .collapsed || display == .compact ? IslandContent.close : IslandContent.open, value: display)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: mediaCount)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ display: IslandHub.Display) -> some View {
        switch display {
        case .collapsed:
            Color.clear
        case .compact:
            if hub.compactItem != nil || hub.workingAgent != nil || hub.countdown != nil {
                CompactContent(item: hub.compactItem, agent: hub.workingAgent, progress: hub.workingProgress,
                               countdown: hub.countdown, metrics: metrics,
                               onBars: { hub.openLyrics() })
                    .transition(IslandContent.transition)
            }
        case .alert:
            if let alert = hub.alert {
                AlertContent(alert: alert, band: metrics.band)
                    .transition(IslandContent.transition)
                    .onTapGesture { hub.dismissAlert() }
            }
        case .page(let page):
            VStack(spacing: 0) {
                TopBar(hub: hub, page: page, metrics: metrics)
                    .frame(height: metrics.band)
                Group {
                    switch page {
                    case .home: HomePage(hub: hub, nowPlaying: hub.nowPlaying, volumes: volumes)
                    case .tool(let id): ToolPage(hub: hub, toolID: id)
                    case .notifications: NotificationsPage(hub: hub)
                    case .lyrics: LyricsPage(hub: hub, store: hub.lyrics, nowPlaying: hub.nowPlaying, volumes: volumes)
                    }
                }
                .padding(.top, IslandMetrics.contentTop)
                .padding(.horizontal, IslandMetrics.inset)
                .padding(.bottom, IslandMetrics.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .transition(IslandContent.transition)
        }
    }
}

// MARK: - Closed, with music playing

/// Artwork with its progress ring on the left of the notch, moving bars on the right.
private struct CompactContent: View {
    let item: MediaItem?
    /// An AI working on Island (see `AgentWork`): the "line" loader takes the artwork's place.
    let agent: String?
    /// How far along that work is, 0-100: shown as "40%" left of the loader.
    var progress: Int? = nil
    /// A running timer: shown ahead of what's playing.
    var countdown: IslandCountdown? = nil
    let metrics: IslandMetrics
    /// Clicking the equalizer bars (music playing) opens the lyrics.
    var onBars: (() -> Void)? = nil

    var body: some View {
        let art = max(14, metrics.notch.height - 12)
        HStack(spacing: 0) {
            Group {
                if let agent {
                    HStack(spacing: 4) {
                        if let progress {
                            Text("\(progress)%")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                                .contentTransition(.numericText(value: Double(progress)))
                                .animation(.easeOut(duration: 0.3), value: progress)
                                .fixedSize()
                        }
                        LineSpinner(spinning: true)
                    }
                    .help("\(agent) is working on Island" + (progress.map { ", \($0)% done" } ?? ""))
                } else if let countdown {
                    CountdownRing(countdown: countdown, size: art)
                } else if let item {
                    ProgressArtwork(item: item, size: art)
                }
            }
            .frame(width: metrics.ear, height: metrics.notch.height)
            Spacer(minLength: metrics.notch.width)
            Group {
                if let agent {
                    AgentMark(name: agent)
                } else if let countdown {
                    CountdownText(countdown: countdown)
                } else if item != nil {
                    PlayingBars()
                }
            }
            .frame(width: metrics.ear, height: metrics.notch.height)
            .contentShape(Rectangle())
            .onTapGesture { if agent == nil, countdown == nil, item != nil { onBars?() } }
            .help(agent == nil && countdown == nil && item != nil ? "Show lyrics" : "")
        }
    }
}

/// The timer's ring beside the notch, filling as time passes.
private struct CountdownRing: View {
    let countdown: IslandCountdown
    let size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            ZStack {
                Circle().stroke(countdown.tint.opacity(0.25), lineWidth: 2.5)
                Circle().trim(from: 0, to: 1 - countdown.progress(at: ctx.date))
                    .stroke(countdown.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: countdown.symbol)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(countdown.tint)
            }
            .frame(width: size, height: size)
            .opacity(countdown.pausedLeft != nil ? 0.5 : 1)
        }
    }
}

/// Time left, on the right of the notch.
private struct CountdownText: View {
    let countdown: IslandCountdown

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(FocusTimer.clock(countdown.left(at: ctx.date)))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(countdown.tint.opacity(countdown.pausedLeft != nil ? 0.5 : 1))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

/// Who is working on Island, on the right of the notch: their logo when Island knows it.
private struct AgentMark: View {
    let name: String

    var body: some View {
        let lower = name.lowercased()
        Group {
            if lower.contains("claude") {
                AILogo.claude.view(size: 14)
            } else if lower.contains("chatgpt") || lower.contains("codex") || lower.contains("gpt") {
                AILogo.chatGPT.view(size: 14)
            } else {
                Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundStyle(.white.opacity(0.9))
    }
}

/// The "line" loader: one bar that steps round | / — \ (45° at a time), white. Drawn as a bar rather than text so
/// every step is the same length. Still, and dimmed, while paused.
private struct LineSpinner: View {
    let spinning: Bool
    private static let step = 0.13

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.step)) { context in
            let i = spinning ? Int(context.date.timeIntervalSinceReferenceDate / Self.step) % 4 : 0
            Capsule()
                .fill(.white.opacity(spinning ? 1 : 0.4))
                .frame(width: 2, height: 12)
                .rotationEffect(.degrees(Double(i) * 45))
                .frame(width: 12, height: 12)
        }
    }
}

/// Four little bars bouncing, like an equalizer.
private struct PlayingBars: NSViewRepresentable {
    /// Core Animation layers that the window server animates by itself. Drawing the bars from SwiftUI made the
    /// whole island render on every frame while music played, which was most of Island's CPU use while closed.
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 16, height: 12))
        view.wantsLayer = true
        for i in 0..<4 {
            let bar = CALayer()
            bar.backgroundColor = NSColor.systemGreen.cgColor
            bar.cornerRadius = 1.25
            bar.frame = CGRect(x: CGFloat(i) * 4.5, y: 0, width: 2.5, height: 12)
            let grow = CABasicAnimation(keyPath: "transform.scale.y")
            grow.fromValue = 0.33
            grow.toValue = 1.0
            grow.duration = 0.32 + Double(i) * 0.07
            grow.timeOffset = Double(i) * 0.11
            grow.autoreverses = true
            grow.repeatCount = .infinity
            grow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            grow.isRemovedOnCompletion = false
            bar.add(grow, forKey: "bounce")
            view.layer?.addSublayer(bar)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: 16, height: 12)
    }
}

// MARK: - Top band (beside the camera)

private struct TopBar: View {
    @ObservedObject var hub: IslandHub
    let page: IslandHub.Page
    let metrics: IslandMetrics

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                if page != .home && page != .lyrics {
                    // Straight back to Home.
                    BarButton(symbol: "chevron.left", help: "Back to Home") { hub.open(.home) }
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            .padding(.leading, IslandMetrics.inset)
            Spacer(minLength: metrics.notch.width + 20)
            HStack(spacing: 6) {
                if page == .lyrics {
                    // Lyrics stay open until this is clicked.
                    BarButton(symbol: "xmark", help: "Close lyrics") { hub.closeLyrics() }
                } else {
                    BarButton(symbol: "magnifyingglass", help: "Search tools and settings") { hub.openBrowse() }
                }
            }
            .padding(.trailing, IslandMetrics.inset)
        }
        .padding(.top, 2)
    }

    private var title: String {
        switch page {
        case .home: return ""
        case .tool(let id): return hub.tool(id)?.name ?? ""
        case .notifications: return "Notifications"
        case .lyrics: return "Lyrics"
        }
    }
}

struct BarButton: View {
    let symbol: String
    var help: String = ""
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(active ? 1 : 0.7))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(.white.opacity(active ? 0.22 : 0.1)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Alert

private struct AlertContent: View {
    let alert: IslandAlert
    let band: CGFloat
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: alert.symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(alert.tint)
                .opacity(pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                if alert.breadcrumb.isEmpty {
                    Text(alert.subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                } else {
                    BreadcrumbText(parts: alert.breadcrumb)
                }
            }
        }
        .lineLimit(1)
        .padding(.top, band)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pulse = true }
    }
}

// MARK: - Home: clock | tasks | media

private struct HomePage: View {
    @ObservedObject var hub: IslandHub
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes

    var body: some View {
        // Three columns between full-height dividers, the same gap on both sides of each divider, and the same inset
        // from the island's border on the left, right and bottom (set by the root).
        HStack(alignment: .top, spacing: 0) {
            ClockColumn(glance: hub.glance)
                .frame(width: HomeLayout.sideColumn)
                .frame(maxHeight: .infinity)
                .padding(.trailing, HomeLayout.gutter)
            ColumnDivider()
                .overlay { GlancePageDots(model: hub.glance) }
            MiddleColumn(hub: hub)
                .padding(.horizontal, HomeLayout.gutter)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ColumnDivider()
            VStack(alignment: .leading, spacing: 8) {
                MediaColumn(nowPlaying: nowPlaying, volumes: volumes, frontID: $hub.frontMediaID,
                            onOpenApp: { hub.collapse() })
                if hub.gifs.showsRow && !hub.mediaItems.isEmpty {
                    SongGifRow(gifs: hub.gifs)
                }
            }
            .padding(.leading, HomeLayout.gutter)
            .frame(width: HomeLayout.mediaColumn + HomeLayout.gutter, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .task(id: songKey) {
                let top = hub.gifItem
                hub.gifs.show(title: top?.track?.title, artist: top?.track?.tabURL == nil ? top?.track?.artist : nil)
            }
        }
        .overlay {
            if let gif = hub.gifs.preview {
                GifPreview(gifs: hub.gifs, gif: gif)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hub.gifs.preview)
    }

    /// Changes when the song GIFs should be looked up again.
    private var songKey: String {
        let top = hub.gifItem
        return "\(top?.track?.title ?? "")|\(top?.track?.artist ?? "")|\(hub.gifs.showsRow)"
    }
}

/// Two cards the full width of the column: the time on the sky, and under it the glance card (weather, limits,
/// reminders, calendar). The time card has a fixed height; the glance card takes the rest, its content centred.
private struct ClockColumn: View {
    @ObservedObject var glance: GlanceModel

    var body: some View {
        VStack(spacing: 8) {
            clock
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: IslandMetrics.timeCard)
                // The sky for the time of day and the weather, darkened a little at the bottom for the date.
                .background {
                    SkyBackdrop(weather: SkyWeather(code: glance.weather?.code),
                                sunrise: glance.weather?.sunrise, sunset: glance.weather?.sunset)
                        .opacity(0.9)
                        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom))
                }
                .clipShape(IslandCard())
            // Weather, reminders or calendar: swipe over it to switch; it remembers the last one.
            GlanceView(model: glance)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(IslandCard().fill(Color(white: 0.07)))
        }
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 2) {
                // Big hours and minutes; the seconds and AM/PM small beside them, one over the other, so it
                // never wraps.
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                        .font(.system(size: 36, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(String(format: ":%02d", Calendar.current.component(.second, from: context.date)))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.75))
                        Text(Self.amPM(context.date))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                // One line for the date, to leave room for the panel below.
                Text(context.date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1)
        }
    }

    private static let amPMFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "a"
        return f
    }()

    /// "PM" or "AM", or nothing when the Mac uses a 24-hour clock.
    static func amPM(_ date: Date) -> String {
        let uses12h = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") ?? true
        return uses12h ? amPMFormatter.string(from: date) : ""
    }
}

private struct MiddleColumn: View {
    @ObservedObject var hub: IslandHub
    @AppStorage("home.showActive") private var active = false
    @State private var draft = ""

    var body: some View {
        Group {
            if active {
                TasksColumn(active: $active, hub: hub)
            } else {
                TodoColumn(hub: hub, store: hub.todos, active: $active, draft: $draft)
            }
        }
    }
}

struct MiddleTabs: View {
    @Binding var active: Bool

    var body: some View {
        Picker("Middle section", selection: $active) {
            Text("To-do").tag(false)
            Text("Active").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .frame(width: 126)
    }
}

private struct TasksColumn: View {
    @Binding var active: Bool
    @ObservedObject var hub: IslandHub
    /// The tool shown on the card, remembered between launches.
    @AppStorage("active.frontTool") private var savedFront = ""
    /// Whether every tool is showing (as full cards, in place of the notifications).
    @State private var listOpen = false
    /// The card at the top of the scrolled list.
    @State private var scrolledTo: String?

    private static let cardHeight: CGFloat = 52

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MiddleTabs(active: $active)
                Spacer()
                if listOpen {
                    // Only while the list is open: closes it.
                    Button { closeList() } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 18, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Close the list")
                    .transition(.opacity)
                }
            }
            .frame(height: 20)
            if hub.tools.isEmpty {
                Text("Nothing running")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
                NotificationList(hub: hub, onOpen: openNotes)
            } else {
                ZStack(alignment: .top) {
                    NotificationList(hub: hub, onOpen: openNotes)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, Self.cardHeight + 8)
                        .opacity(listOpen ? 0 : 1)
                        .allowsHitTesting(!listOpen)
                    // One scrolling list: the front card first, the other tools under it. Closed, it's just the
                    // front card; open, the others drop down from under it and the whole list scrolls together.
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 6) {
                            if let tool = front {
                                card(tool, chosen: listOpen) {
                                    if hub.tools.count == 1 { hub.open(.tool(tool.id)) }
                                    else if listOpen { closeList() } else { listOpen = true }
                                }
                                .id(tool.id)
                                .zIndex(1)
                            }
                            ForEach(Array((listOpen ? otherTools : []).enumerated()), id: \.element.id) { index, tool in
                                card(tool, chosen: false) {
                                    savedFront = tool.id
                                    closeList()
                                }
                                .id(tool.id)
                                .transition(Self.drop(index))
                            }
                        }
                        .scrollTargetLayout()
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .scrollPosition(id: $scrolledTo, anchor: .top)
                    .scrollDisabled(!listOpen)
                    .frame(maxHeight: listOpen ? .infinity : Self.cardHeight, alignment: .top)
                    // Clicking empty space under the cards closes the list.
                    .background(Color.black.opacity(0.001).onTapGesture { closeList() }.allowsHitTesting(listOpen))
                }
                .frame(maxHeight: listOpen || !hub.events.isEmpty ? .infinity : nil, alignment: .top)
                .clipped()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: listOpen)
        .onChange(of: hub.expanded) { _, open in if !open { listOpen = false } }
        .onExitCommand { closeList() }   // Esc
    }

    /// Clicking anywhere on the notifications under the card opens them on a page of their own.
    private func openNotes() {
        guard !hub.events.isEmpty else { return }
        listOpen = false
        hub.open(.notifications)
    }

    /// Scrolls back to the top first, then folds the other cards back up under the front one.
    private func closeList() {
        guard listOpen else { return }
        let atTop = scrolledTo == nil || scrolledTo == front?.id
        withAnimation(.easeOut(duration: 0.2)) { scrolledTo = front?.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + (atTop ? 0 : 0.22)) { listOpen = false }
    }

    /// Card `index` (0 is the first under the front card) starts where the front card is, slightly smaller and
    /// invisible, and springs down to its place a beat after the one before; folding up reverses it.
    private static func drop(_ index: Int) -> AnyTransition {
        let lift = -CGFloat(index + 1) * (cardHeight + 6)
        return AnyTransition.modifier(active: DropOffset(y: lift, scale: 0.95, opacity: 0),
                                      identity: DropOffset(y: 0, scale: 1, opacity: 1))
            .animation(.spring(response: 0.36, dampingFraction: 0.8).delay(Double(index) * 0.04))
    }

    private struct DropOffset: ViewModifier {
        let y: CGFloat
        let scale: CGFloat
        let opacity: Double
        func body(content: Content) -> some View {
            content.scaleEffect(scale, anchor: .top).offset(y: y).opacity(opacity)
        }
    }

    /// Every tool except the one on the card: the ones that are on first, then alphabetical.
    private var otherTools: [IslandTool] { sortedTools.filter { $0.id != front?.id } }

    /// The tool on the card: the one you picked last, else the first that's on, else the first.
    private var front: IslandTool? {
        hub.tools.first { $0.id == savedFront } ?? hub.tools.first { $0.isOn } ?? hub.tools.first
    }

    /// A full-size tool card. Clicking its icon opens the tool's settings; clicking the rest runs `pick`.
    private func card(_ tool: IslandTool, chosen: Bool, pick: @escaping () -> Void) -> some View {
        toolRow(tool, compact: false, onIcon: { hub.open(.tool(tool.id)) }, pick: pick)
            .padding(.horizontal, 9)
            .frame(height: Self.cardHeight)
            .background(IslandCard().fill(Color(white: chosen ? 0.11 : 0.07)))
    }

    /// Turned-on tools first, then alphabetical.
    private var sortedTools: [IslandTool] {
        hub.tools.sorted { a, b in
            a.isOn != b.isOn ? a.isOn : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Icon, name, a one-line status and the on/off switch. Clicking the text opens the tool's page,
    /// or, in the dropdown, picks it for the card.
    private func toolRow(_ tool: IslandTool, compact: Bool, onIcon: (() -> Void)? = nil,
                         pick: (() -> Void)? = nil) -> some View {
        toolRow(tool, compact: compact, onIcon: onIcon, pick: pick) { EmptyView() }
    }

    private func toolRow<Accessory: View>(_ tool: IslandTool, compact: Bool, onIcon: (() -> Void)? = nil,
                                          pick: (() -> Void)? = nil,
                                          @ViewBuilder accessory: () -> Accessory) -> some View {
        let activity = hub.activities.first { $0.id == tool.id }
        // Monochrome like the Apps grid: a white glyph on black, dimmed while the tool is off.
        let glyph: Color = tool.isOn ? .white : .white.opacity(0.4)
        let icon: CGFloat = compact ? 22 : 30
        return HStack(spacing: 8) {
            Button {
                if let pick { pick() } else { hub.open(.tool(tool.id)) }
            } label: {
                HStack(spacing: compact ? 7 : 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous).fill(.black)
                        RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 1)
                        Image(systemName: activity?.symbol ?? tool.symbol)
                            .font(.system(size: compact ? 10 : 13, weight: .semibold))
                            .foregroundStyle(glyph)
                    }
                    .frame(width: icon, height: icon)
                    .contentShape(Rectangle())
                    .onTapGesture { (onIcon ?? pick ?? { hub.open(.tool(tool.id)) })() }
                    .help(onIcon != nil ? "Open \(tool.name) settings" : "")
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(tool.name)
                                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                                .foregroundStyle(.white)
                            if activity?.isLive == true {
                                Circle().fill(Color.green).frame(width: 6, height: 6)
                            }
                        }
                        Text(activity?.detail ?? tool.statusLine)
                            .font(.system(size: compact ? 10 : 11))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(compact ? 1 : 2)
                            .fixedSize(horizontal: false, vertical: !compact)
                    }
                    .lineLimit(1)
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            accessory()
            DrumSwitch(isOn: Binding(get: { tool.isOn }, set: { on in
                tool.setOn(on)
                hub.objectWillChange.send()
            }))
            .help("Turn \(tool.name) \(tool.isOn ? "off" : "on")")
        }
    }
}

/// The three newest events from the tools, under the tool card. Clicking anywhere on them opens every notification on
/// a page of its own (`NotificationsPage`).
private struct NotificationList: View {
    @ObservedObject var hub: IslandHub
    var onOpen: (() -> Void)? = nil
    static let shown = 3

    var body: some View {
        if hub.events.isEmpty {
            Text("No notifications")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.35))
                .padding(.top, 2)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(hub.events.prefix(Self.shown)) { event in
                        HStack(spacing: 7) {
                            Image(systemName: event.symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(event.tint)
                                .frame(width: 14)
                            Text(event.text)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text(Self.ago(event.date, now: context.date))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.4))
                        }
                    }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { onOpen?() }
            }
            .help(onOpen != nil ? "Show all notifications" : "")
        }
    }

    /// "now", "5 min ago", "2 hr ago", or the time for anything from an earlier day.
    static func ago(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if Calendar.current.isDate(date, inSameDayAs: now) { return "\(Int(s / 3600)) hr ago" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Every notification, newest first, each on a card with its whole text (up to two lines). The back button in the
/// top band goes straight to Home.
private struct NotificationsPage: View {
    @ObservedObject var hub: IslandHub

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(hub.events) { event in
                        HStack(spacing: 10) {
                            ZStack {
                                Circle().fill(Color.white.opacity(0.08))
                                Image(systemName: event.symbol)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(event.tint)
                            }
                            .frame(width: 24, height: 24)
                            Text(event.text)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(NotificationList.ago(event.date, now: context.date))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(IslandCard(radius: 9).fill(Color(white: 0.07)))
                        .scrollTransition(.interactive, axis: .vertical) { row, phase in
                            row.rotation3DEffect(.degrees(phase.value * -40), axis: (x: 1, y: 0, z: 0))
                                .opacity(1 - abs(phase.value) * 0.5)
                        }
                        .help(event.text)
                    }
                }
            }
        }
        .onExitCommand { hub.open(.home) }   // Esc
    }
}

/// A small on/off switch drawn entirely in SwiftUI: green when on, with a knob that slides.
private struct DrumSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Color.green : Color.white.opacity(0.2))
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .padding(1.5)
            }
            .frame(width: 26, height: 15)
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct ActivityRow: View {
    let activity: IslandActivity
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(activity.tint.opacity(0.22))
                Image(systemName: activity.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(activity.tint)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(activity.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    if activity.isLive {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                            .opacity(pulse ? 0.3 : 1)
                            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                            .onAppear { pulse = true }
                    }
                }
                Text(activity.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            }
            // Wrap instead of cutting text off with "...".
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
        .contentShape(Rectangle())
    }
}

private struct MediaColumn: View {
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes
    @Binding var frontID: String?
    var onOpenApp: () -> Void = {}

    var body: some View {
        let items = MediaItem.list(sources: volumes.sources, tracks: nowPlaying.tracks)
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                // A card the size of the column, like the clock column's cards, with its content in the middle.
                VStack(spacing: 8) {
                    ZStack {
                        Circle().fill(.white.opacity(0.08))
                        Image(systemName: "music.note").font(.system(size: 15)).foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(width: 40, height: 40)
                    Text("Nothing playing")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(IslandCard().fill(Color(white: 0.07)))
            }
            if !items.isEmpty {
                MediaStack(items: items, nowPlaying: nowPlaying, volumes: volumes, frontID: $frontID, onOpenApp: onOpenApp)
            }
            if let note = volumes.note ?? nowPlaying.note {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Artwork, or the app's icon when there's none.
private struct Artwork: View {
    let item: MediaItem
    let size: CGFloat

    var body: some View {
        Group {
            if let url = item.track?.artworkURL {
                AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { iconView }
            } else {
                iconView
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
    }

    @ViewBuilder private var iconView: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let icon = item.source.icon {
                Image(nsImage: icon).resizable().scaledToFit().padding(size * 0.12)
            } else {
                Image(systemName: "music.note").foregroundStyle(.white.opacity(0.5))
            }
        }
    }
}

/// Artwork with the playback progress drawn as a ring around its edge, starting at the top
/// center and going clockwise. Without a known position it's just the artwork.
private struct ProgressArtwork: View {
    let item: MediaItem
    let size: CGFloat
    /// When set, swiping up on the artwork (two fingers or the mouse wheel) goes forward, down goes back.
    var onSeek: ((Double) -> Void)? = nil
    @State private var scrub: Double?
    @State private var commit: DispatchWorkItem?

    var body: some View {
        let radius = size * 0.2
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = item.track?.duration ?? 0
            let progress = scrub.flatMap { duration > 0 ? $0 / duration : nil } ?? item.track?.progress(at: context.date)
            Artwork(item: item, size: size)
                .padding(3)
                .overlay {
                    if let progress {
                        let ring = TopStartRoundedRect(cornerRadius: radius + 3)
                        ZStack {
                            ring.stroke(.white.opacity(0.12), lineWidth: 2.5)
                            ring.trim(from: 0, to: progress)
                                .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .animation(scrub == nil ? .linear(duration: 0.5) : nil, value: progress)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let scrub {
                        Text("\(Self.clock(scrub)) / \(Self.clock(duration))")
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.black.opacity(0.8)))
                            .offset(y: 4)
                    }
                }
                .overlay {
                    if onSeek != nil, duration > 0 {
                        ScrollCatcher { up, precise in swiped(up, precise: precise) }
                    }
                }
        }
    }

    private func swiped(_ up: CGFloat, precise: Bool) {
        guard let onSeek, let track = item.track, let duration = track.duration, duration > 0 else { return }
        let start = scrub ?? (track.progress(at: Date()) ?? 0) * duration
        let step = precise ? Double(up) * 0.15 : Double(up) * 5   // trackpad ~0.15 s per point, wheel 5 s per notch
        let target = min(max(0, duration - 1), max(0, start + step))
        scrub = target
        commit?.cancel()
        let work = DispatchWorkItem {
            onSeek(target)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { scrub = nil }
        }
        commit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private static func clock(_ s: Double) -> String {
        let t = Int(max(0, s).rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Catches vertical scroll-wheel and two-finger trackpad swipes over a view and reports how far
/// the fingers moved up (positive) or down (negative), whatever the Natural scrolling setting.
/// Clicks pass through to whatever is underneath.
struct ScrollCatcher: NSViewRepresentable {
    let onScroll: (CGFloat, Bool) -> Void

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Sideways swipes aren't ours: they fall through to the media stack (switching sources).
            guard let e = NSApp.currentEvent, e.type == .scrollWheel,
                  abs(e.scrollingDeltaX) <= abs(e.scrollingDeltaY) else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase.isEmpty else { return }
            let dy = event.scrollingDeltaY
            guard dy != 0, abs(dy) >= abs(event.scrollingDeltaX) else { return }
            onScroll?(event.isDirectionInvertedFromDevice ? -dy : dy, event.hasPreciseScrollingDeltas)
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }
}

/// A rounded rectangle whose outline starts at the top center and runs clockwise,
/// so a trimmed stroke fills like a clock hand.
private struct TopStartRoundedRect: Shape {
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// A big card for one of the top two sources: artwork with the app's badge, title, artist,
/// controls and a volume knob.
struct MediaCard: View {
    let item: MediaItem
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes
    var onOpenApp: () -> Void = {}
    /// The artwork as a spinning CD (the lyrics page) instead of a square with a progress ring.
    var disc = false

    /// Clicking the artwork or the song's name brings its app (Spotify, Music, the browser…) to the front.
    private func openApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.source.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
        onOpenApp()
    }

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if disc {
                    SpinningDisc(item: item, size: 56)
                } else {
                    ProgressArtwork(item: item, size: 50, onSeek: { seconds in
                        if let track = item.track { nowPlaying.seek(to: seconds, bundleID: item.source.bundleID, track: track) }
                    })
                }
            }
                .overlay(alignment: .bottomTrailing) {
                    if item.track?.artworkURL != nil, let icon = item.source.icon {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                            .shadow(color: .black.opacity(0.5), radius: 2)
                            .offset(x: 4, y: 4)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { openApp() }
                .help("Open \(item.source.name)")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    MarqueeText(text: item.title, font: .system(size: 12, weight: .semibold), color: .white)
                        .layoutPriority(-1)
                        .contentShape(Rectangle())
                        .onTapGesture { openApp() }
                        .help("Open \(item.source.name)")
                    if let track = item.track, track.tabURL == nil,
                       item.source.bundleID == "com.spotify.client" || item.source.bundleID == "com.apple.Music" {
                        LikeButton(item: item, track: track, nowPlaying: nowPlaying).fixedSize()
                    }
                }
                MarqueeText(text: item.subtitle, font: .system(size: 11), color: .white.opacity(0.55))
                    .contentShape(Rectangle())
                    .onTapGesture { openApp() }
                    .help("Open \(item.source.name)")
                HStack(spacing: 12) {
                    MediaButton(symbol: "backward.fill") { nowPlaying.perform(.previous, bundleID: item.source.bundleID, track: item.track) }
                    MediaButton(symbol: item.isPlaying ? "pause.fill" : "play.fill", size: 15) {
                        nowPlaying.perform(.playPause, bundleID: item.source.bundleID, track: item.track)
                    }
                    MediaButton(symbol: "forward.fill") { nowPlaying.perform(.next, bundleID: item.source.bundleID, track: item.track) }
                }
                .padding(.top, 3)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            ItemKnob(item: item, size: 40, nowPlaying: nowPlaying, volumes: volumes)
        }
        .padding(7)
        .background(IslandCard().fill(.white.opacity(0.06)))
    }
}

/// The artwork as a CD: a round disc with a hole in the middle and a sheen, turning while the song plays (one turn
/// every 4 s) and stopping where it is when paused. The song's progress runs round its edge.
struct SpinningDisc: View {
    let item: MediaItem
    let size: CGFloat
    /// Where the disc had turned to when it last stopped, and when it started turning again.
    @State private var restAngle: Double = 0
    @State private var spinningSince: Date?

    private static let secondsPerTurn = 4.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !item.isPlaying)) { ctx in
            let angle = restAngle + (spinningSince.map { ctx.date.timeIntervalSince($0) / Self.secondsPerTurn * 360 } ?? 0)
            ZStack {
                disc.rotationEffect(.degrees(angle))
                if let progress = item.track?.progress(at: ctx.date) {
                    Circle().stroke(.white.opacity(0.12), lineWidth: 2)
                    Circle().trim(from: 0, to: progress)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: size, height: size)
        }
        .onAppear { if item.isPlaying { spinningSince = Date() } }
        .onChange(of: item.isPlaying) { _, playing in
            if playing {
                spinningSince = Date()
            } else if let since = spinningSince {
                restAngle = (restAngle + Date().timeIntervalSince(since) / Self.secondsPerTurn * 360)
                    .truncatingRemainder(dividingBy: 360)
                spinningSince = nil
            }
        }
    }

    private var disc: some View {
        let d = size - 6
        return ZStack {
            Group {
                if let url = item.track?.artworkURL {
                    AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color(white: 0.15) }
                } else {
                    Color(white: 0.15)
                }
            }
            .frame(width: d, height: d)
            .clipShape(Circle())
            // Grooves and a sheen, so it reads as a disc and you can see it turn.
            Circle().strokeBorder(.black.opacity(0.25), lineWidth: d * 0.12).padding(d * 0.2)
            Circle().fill(AngularGradient(colors: [.white.opacity(0), .white.opacity(0.22), .white.opacity(0),
                                                   .white.opacity(0.16), .white.opacity(0)], center: .center))
            // The hole.
            Circle().fill(Color(white: 0.75)).frame(width: d * 0.24)
            Circle().fill(.black).frame(width: d * 0.1)
        }
        .frame(width: d, height: d)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
    }
}

/// A slim row for the third source onward: icon, title, play/pause, small knob.
/// Every audio source as a stack of cards, one in front. Swipe up or down with two fingers (or roll the
/// wheel) over the card to bring the next or previous source to the front. The island stays the same height
/// however many sources there are. Swipes on the artwork still seek and on the knob still set the volume.
private struct MediaStack: View {
    let items: [MediaItem]
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes
    @Binding var frontID: String?
    var onOpenApp: () -> Void = {}
    @State private var travel: CGFloat = 0
    @State private var settle: DispatchWorkItem?
    @State private var turned = false

    /// How many cards peek out behind the front one.
    private static let behind = 2
    static let peek: CGFloat = 5

    var body: some View {
        let front = items.firstIndex { $0.id == frontID } ?? 0
        let peeking = items.count > 1 ? Self.peek * CGFloat(min(Self.behind, items.count - 1)) : 0
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .leading) {
                ForEach(Array(items.enumerated()).reversed(), id: \.element.id) { index, item in
                    let depth = (index - front + items.count) % items.count
                    if depth <= Self.behind {
                        // Cards behind peek out to the right as plain outlines, so their text never shows through.
                        MediaCard(item: item, nowPlaying: nowPlaying, volumes: volumes, onOpenApp: onOpenApp)
                            .opacity(depth == 0 ? 1 : 0)
                            .background(IslandCard()
                                .fill(Color(white: depth == 0 ? 0.07 : 0.13 - 0.03 * Double(depth))))
                            .allowsHitTesting(depth == 0)
                            .scaleEffect(1 - 0.05 * CGFloat(depth), anchor: .trailing)
                            .offset(x: Self.peek * CGFloat(depth) + (depth == 0 ? travel : 0))
                            .zIndex(Double(-depth))
                            .transition(.opacity)
                    }
                }
            }
            .padding(.trailing, peeking)
            .overlay {
                if items.count > 1 { StackSwipeCatcher { right, precise in swiped(right, precise: precise, front: front) } }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: frontID)
            if items.count > 1 {
                // Which card is in front.
                HStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, _ in
                        Capsule()
                            .fill(.white.opacity(index == front ? 0.85 : 0.25))
                            .frame(width: index == front ? 10 : 4, height: 3)
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.2), value: front)
            }
        }
        .onChange(of: items.map(\.id)) { _, ids in
            if let frontID, !ids.contains(frontID) { self.frontID = nil }
        }
    }

    /// Moves the front card sideways with the fingers a little, then flips once per swipe:
    /// fingers left brings the next source forward, fingers right the previous one.
    private func swiped(_ right: CGFloat, precise: Bool, front: Int) {
        let count = items.count
        guard count > 1 else { return }
        if !turned {
            travel = max(-14, min(14, travel + (precise ? right * 0.3 : right * 6)))   // ~40 pt of finger travel flips a card
            if abs(travel) >= 12 || !precise {
                let next = right < 0 ? (front + 1) % count : (front - 1 + count) % count
                frontID = items[next].id
                turned = true
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { travel = 0 }
            }
        }
        settle?.cancel()
        let work = DispatchWorkItem {
            turned = false
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { travel = 0 }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}

/// Catches sideways two-finger swipes (and shift + mouse wheel) over the card stack, ignoring momentum,
/// and reports how far the fingers moved right (negative: left). Mostly-vertical scrolls pass straight
/// through to the artwork (seek) and the knob (volume), and clicks always pass through.
private struct StackSwipeCatcher: NSViewRepresentable {
    let onScroll: (CGFloat, Bool) -> Void

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, e.type == .scrollWheel,
                  abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase.isEmpty else { return }
            let dx = event.scrollingDeltaX
            guard dx != 0, abs(dx) > abs(event.scrollingDeltaY) else { return }
            onScroll?(event.isDirectionInvertedFromDevice ? dx : -dx, event.hasPreciseScrollingDeltas)
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }
}

private struct MediaRow: View {
    let item: MediaItem
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes

    var body: some View {
        HStack(spacing: 8) {
            Artwork(item: item, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(item.isPlaying ? 0.95 : 0.6))
                Text(item.track?.tabURL != nil ? "\(item.subtitle) · \(item.source.name)" : item.source.name)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            MediaButton(symbol: item.isPlaying ? "pause.fill" : "play.fill") {
                nowPlaying.perform(.playPause, bundleID: item.source.bundleID, track: item.track)
            }
            MediaButton(symbol: "forward.fill", size: 10) { nowPlaying.perform(.next, bundleID: item.source.bundleID, track: item.track) }
            ItemKnob(item: item, size: 24, nowPlaying: nowPlaying, volumes: volumes)
        }
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.04)))
    }
}

/// A browser tab's knob sets that tab's own volume (0-100%). Otherwise it sets the whole
/// app's volume (0-150%), which for a browser covers all its tabs.
private struct ItemKnob: View {
    let item: MediaItem
    let size: CGFloat
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes

    var body: some View {
        if item.hasTabVolume, let track = item.track {
            VolumeKnob(value: item.knobValue, size: size, maxValue: 1) { v, _ in
                nowPlaying.setTabVolume(v, bundleID: item.source.bundleID, track: track)
            }
        } else {
            VolumeKnob(value: item.source.gain, size: size) { v, final in
                volumes.setGain(item.source.id, v, final: final)
            }
        }
    }
}

/// One line of text that scrolls sideways when it doesn't fit, as a seamless loop (text, 30 pt gap, text again):
/// waits 1.5 s, glides left at 30 pt/s until the copy is where the original began, then waits again. Text that fits
/// stays still. The edges fade while it scrolls. It restarts from the beginning when the text changes, and the
/// timeline only ticks while the text overflows and is on screen.
struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    @State private var fullWidth: CGFloat = 0
    @State private var start = Date()

    private static let pause = 1.5
    private static let speed: CGFloat = 30
    private static let gap: CGFloat = 30

    var body: some View {
        // The hidden copy gives the line its height and its natural width (shrinking when space is short).
        Text(text).font(font).lineLimit(1).hidden()
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    let overflows = fullWidth > geo.size.width + 0.5
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !overflows)) { ctx in
                        HStack(spacing: Self.gap) {
                            label
                                .background(GeometryReader { g in
                                    Color.clear.onAppear { fullWidth = g.size.width }
                                        .onChange(of: g.size.width) { _, w in fullWidth = w }
                                })
                            if overflows { label }
                        }
                        .offset(x: -offset(overflows, at: ctx.date))
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .clipped()
                    .mask(
                        LinearGradient(stops: overflows
                                       ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                          .init(color: .black, location: 0.93), .init(color: .clear, location: 1)]
                                       : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                }
            }
            .onChange(of: text) { _, _ in start = Date() }
    }

    private var label: some View { Text(text).font(font).foregroundStyle(color).fixedSize() }

    private func offset(_ overflows: Bool, at date: Date) -> CGFloat {
        guard overflows else { return 0 }
        let distance = fullWidth + Self.gap
        let travel = Double(distance / Self.speed)
        let cycle = Self.pause + travel
        let t = max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: cycle)
        return t < Self.pause ? 0 : CGFloat((t - Self.pause) / travel) * distance
    }
}

/// The heart on a Spotify or Apple Music card. Spotify: saved to Liked Songs through Spotify's Web API (connect in
/// Song GIFs settings; when not connected, a click opens them). Apple Music: the song's favourite heart, no sign-in.
private struct LikeButton: View {
    let item: MediaItem
    let track: NowPlaying.Track
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject private var spotify = SpotifyLibrary.shared
    @State private var bounce = false
    @State private var musicOverride: Bool?

    private var isSpotify: Bool { item.source.bundleID == "com.spotify.client" }
    private var on: Bool {
        if isSpotify { return track.uri.flatMap { spotify.liked[$0] } ?? false }
        return musicOverride ?? track.favorited ?? false
    }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) { bounce = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { bounce = false }
            }
            if isSpotify {
                if let uri = track.uri { spotify.toggle(uri, title: track.title) } else { spotify.toggle("", title: track.title) }
            } else {
                let now = !on
                musicOverride = now
                nowPlaying.setFavorite(now, bundleID: item.source.bundleID)
                if now { spotify.hub?.notify(symbol: "heart.fill", tint: .pink, text: "Favourited \(track.title)") }
            }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? (isSpotify ? Color.green : Color.pink) : .white.opacity(isSpotify && !spotify.connected ? 0.35 : 0.8))
                .scaleEffect(bounce ? 1.35 : 1)
                .frame(width: 16, height: 15)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSpotify ? (spotify.connected ? (on ? "Remove from Liked Songs" : "Save to Liked Songs")
                                             : "Connect Spotify in Song GIFs settings to like songs")
                        : (on ? "Unfavourite" : "Favourite"))
        .onAppear { if isSpotify, let uri = track.uri { spotify.check(uri) } }
        .onChange(of: track.uri) { _, uri in if isSpotify, let uri { spotify.check(uri) } }
        .onChange(of: track.title) { _, _ in musicOverride = nil }
        .onChange(of: track.favorited) { _, _ in musicOverride = nil }
    }
}

private struct MediaButton: View {
    let symbol: String
    var size: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A volume knob, 0% to 150%. Swipe up (two fingers or the mouse wheel) to turn it up, down to turn it down.
/// It clicks into place at 100%; double-click to reset to 100%.
struct VolumeKnob: View {
    let value: Float
    let size: CGFloat
    var maxValue: Float = AppVolumes.maxGain
    let onChange: (Float, Bool) -> Void
    @State private var raw: Float?
    @State private var live: Float?
    @State private var commit: DispatchWorkItem?

    private let sweep: Double = 0.75 // the arc covers 270°

    var body: some View {
        let v = live ?? value
        let frac = Double(v / maxValue)
        let line = max(2, size * 0.09)
        ZStack {
            Circle()
                .trim(from: 0, to: sweep)
                .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: sweep * frac)
                .stroke(v > 1 ? Color.orange : Color.white, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .fill(Color.white.opacity(0.1))
                .padding(line * 1.8)
            Capsule()
                .fill(Color.white)
                .frame(width: max(1.5, size * 0.05), height: size * 0.17)
                .offset(y: -size * 0.2)
                .rotationEffect(.degrees(-135 + 270 * frac))
            if size >= 36 {
                Text("\(Int((v * 100).rounded()))")
                    .font(.system(size: 8, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .offset(y: size * 0.36)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onTapGesture(count: 2) { onChange(1, true) }
        .overlay { ScrollCatcher { up, precise in swiped(up, precise: precise) } }
        .help("Volume \(Int((v * 100).rounded()))%. Swipe up or down with two fingers; double-click for 100%.")
    }

    /// Two-finger swipe (or mouse wheel) up turns it up, down turns it down. Sticks at 100% on the way past.
    private func swiped(_ up: CGFloat, precise: Bool) {
        let start = raw ?? value
        let step = precise ? Float(up) / 200 : Float(up) * 0.05   // trackpad: ~200 pt for 0-100%; wheel: 5% per notch
        let r = min(maxValue, max(0, start + step))
        raw = r
        var next = r
        if maxValue > 1, abs(next - 1) < 0.04 { next = 1 }
        live = next
        onChange(next, false)
        commit?.cancel()
        let work = DispatchWorkItem {
            onChange(next, true)
            raw = nil
            live = nil
        }
        commit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}

struct ColumnHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.4))
    }
}

// MARK: - Breadcrumb

/// "Island › Awareness › Alert sound": where a setting lives, the last part brightest.
struct BreadcrumbText: View {
    let parts: [String]
    var size: CGFloat = 12

    var body: some View {
        parts.enumerated().reduce(Text("")) { text, item in
            let (i, part) = item
            let last = i == parts.count - 1
            return text
                + Text(i == 0 ? "" : Breadcrumb.separator).foregroundColor(.white.opacity(0.35))
                + Text(part).foregroundColor(.white.opacity(last ? 0.85 : 0.55))
        }
        .font(.system(size: size, weight: .medium))
        .lineLimit(1)
        .truncationMode(.head)
    }
}

// MARK: - A tool's settings

private struct ToolPage: View {
    @ObservedObject var hub: IslandHub
    let toolID: String

    var body: some View {
        if let tool = hub.tool(toolID) {
            ScrollView(.vertical, showsIndicators: false) {
                tool.makeSettingsView()
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("This tool isn\u{2019}t available.").foregroundStyle(.white.opacity(0.5))
        }
    }
}

// MARK: - Controls tools can use in their settings

/// A row of capsules to pick one value. Used instead of pop-up menus, which would close the island.
struct ChipPicker<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value
    let onPick: (Value) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options, id: \.0) { option in
                    let on = option.0 == selection
                    Button { onPick(option.0) } label: {
                        Text(option.1)
                            .font(.system(size: 11, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// A labelled settings row.
struct SettingRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 118, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(prominent ? .black : .white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}
