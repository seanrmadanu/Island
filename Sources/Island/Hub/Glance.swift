import AppKit
import CoreLocation
import EventKit
import SwiftUI

/// The little area under the clock: weather, today's calendar and reminders, one at a time.
/// Swipe up or down with two fingers (or roll the wheel) to switch; the island remembers the last one
/// and opens on it next time.
///
/// - Weather: Open-Meteo (free, no key), for the Mac's approximate location (rounded to ~1 km).
/// - Calendar: the next events from today to tomorrow night, from the Calendar app.
/// - Reminders: incomplete reminders, soonest due first, from the Reminders app.
/// Each asks macOS for permission the first time its page is shown, not before.
@MainActor
final class GlanceModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Page: String, CaseIterable { case weather, limits, reminders, calendar }
    /// Claude and ChatGPT plan usage (Limits page), read from local files only.
    @Published private(set) var claudeLimits: UsageLimits?
    @Published private(set) var codexLimits: UsageLimits?
    /// The Limits page is shown only while the AI Limits tool is on.
    @Published private(set) var limitsShown = true
    private var limitsTimer: Timer?
    /// The pages you can swipe through, in order.
    var pages: [Page] { Page.allCases.filter { $0 != .limits || limitsShown } }

    func setLimitsShown(_ shown: Bool) {
        limitsShown = shown
        if !shown, page == .limits { show(.weather) }
        if shown { refreshLimits() }
    }

    /// Re-reads the usage files every `minutes` (cheap: two small local files).
    func setLimitsInterval(minutes: Double) {
        limitsTimer?.invalidate()
        limitsTimer = Timer.scheduledTimer(withTimeInterval: max(60, minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in if self?.limitsShown == true { self?.refreshLimits() } }
        }
    }

    struct Weather: Equatable {
        var place: String
        var temperature: Int
        var high: Int
        var low: Int
        var symbol: String
        var summary: String
        var hours: [(time: Date, temperature: Int, symbol: String)]
        /// The WMO weather code now, and today's sunrise and sunset: for the sky behind the clock.
        var code: Int? = nil
        var sunrise: Date? = nil
        var sunset: Date? = nil
        static func == (a: Weather, b: Weather) -> Bool {
            a.place == b.place && a.temperature == b.temperature && a.summary == b.summary && a.hours.count == b.hours.count
                && a.code == b.code && a.sunrise == b.sunrise && a.sunset == b.sunset
        }
    }

    struct Item: Identifiable, Equatable {
        var id: String
        var title: String
        var detail: String
        var color: Color
    }

    @Published private(set) var page: Page
    @Published private(set) var weather: Weather?
    @Published private(set) var events: [Item] = []
    @Published private(set) var reminders: [Item] = []
    /// Why a page has nothing to show ("Location is off", "Calendar access is off"...).
    @Published private(set) var problem: [Page: String] = [:]

    private static let pageKey = "infoPanel.page"
    private static let cityKey = "infoPanel.city"
    /// A city typed in by hand. Used instead of the Mac's location when set (or when location is off).
    @Published private(set) var city = UserDefaults.standard.string(forKey: "infoPanel.city") ?? ""
    private var timer: Timer?
    private let store = EKEventStore()
    private let location = CLLocationManager()
    private var weatherFetchedAt = Date.distantPast
    private var lastLocation: CLLocation?
    private var place = ""

    override init() {
        page = Page(rawValue: UserDefaults.standard.string(forKey: Self.pageKey) ?? "") ?? .weather
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyKilometer
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: true) }
        }
        // Weather stays fresh every 30 minutes while Island runs (only once it's been allowed; never prompts).
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.backgroundWeather() }
        }
    }

    private func backgroundWeather() {
        if !city.isEmpty { fetchCity(force: true); return }
        let s = location.authorizationStatus
        if s == .authorizedAlways || s == .authorized { location.requestLocation() }
    }

    func setCity(_ name: String) {
        city = name.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(city, forKey: Self.cityKey)
        problem[.weather] = nil
        weather = nil
        refreshWeather(force: true)
    }

    /// Looks the typed city up with Open-Meteo's geocoder, then fetches its weather.
    private func fetchCity(force: Bool) {
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1")]
        guard let url = c.url else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hit = (json["results"] as? [[String: Any]])?.first,
                  let lat = hit["latitude"] as? Double, let lon = hit["longitude"] as? Double
            else {
                problem[.weather] = "Couldn\u{2019}t find \u{201C}\(city)\u{201D}"
                return
            }
            place = hit["name"] as? String ?? city
            fetchWeather(at: CLLocation(latitude: lat, longitude: lon), named: true)
        }
    }

    /// Next or previous page, wrapping around. Remembered for next time.
    func turn(_ forward: Bool) {
        let all = pages
        let i = all.firstIndex(of: page) ?? 0
        page = all[(i + (forward ? 1 : all.count - 1)) % all.count]
        UserDefaults.standard.set(page.rawValue, forKey: Self.pageKey)
        refresh()
    }

    /// Shows this page (no wrap-around). Remembered for next time.
    func show(_ p: Page) {
        guard p != page else { return }
        page = p
        UserDefaults.standard.set(page.rawValue, forKey: Self.pageKey)
        refresh()
    }

    /// Loads every page that's already allowed, so swiping never waits on a fetch. Never asks for permission:
    /// a page still asks the first time it's shown.
    func preload() {
        refreshWeather(force: false)
        refreshLimits()
        if EKEventStore.authorizationStatus(for: .event) != .notDetermined { refreshEvents() }
        if EKEventStore.authorizationStatus(for: .reminder) != .notDetermined { refreshReminders() }
    }

    /// Called when the island opens and when the page changes. Only the page in view is loaded.
    func refresh(force: Bool = false) {
        switch page {
        case .weather: refreshWeather(force: force)
        case .limits: refreshLimits()
        case .calendar: refreshEvents()
        case .reminders: refreshReminders()
        }
    }

    // MARK: Limits

    /// Reads both usage files off the main thread; cheap, so it runs whenever the page is shown or the island opens.
    func refreshLimits() {
        Task.detached(priority: .utility) {
            let claude = UsageLimits.readClaude(), codex = UsageLimits.readCodex()
            await MainActor.run {
                if self.claudeLimits != claude { self.claudeLimits = claude }
                if self.codexLimits != codex { self.codexLimits = codex }
            }
        }
    }

    // MARK: Weather

    private func refreshWeather(force: Bool) {
        guard force || Date().timeIntervalSince(weatherFetchedAt) > 30 * 60 || weather == nil else { return }
        if !city.isEmpty { fetchCity(force: force); return }
        switch location.authorizationStatus {
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        case .denied, .restricted:
            problem[.weather] = "Location is off"
        default:
            location.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.page == .weather, manager.authorizationStatus != .notDetermined { self.refreshWeather(force: true) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in self.fetchWeather(at: loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if self.weather == nil { self.problem[.weather] = "Couldn\u{2019}t find your location" }
        }
    }

    private func fetchWeather(at loc: CLLocation, named: Bool = false) {
        // Rounded to two decimals (~1 km): plenty for weather.
        let lat = (loc.coordinate.latitude * 100).rounded() / 100
        let lon = (loc.coordinate.longitude * 100).rounded() / 100
        let fahrenheit = Locale.current.measurementSystem == .us
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: "\(lat)"), .init(name: "longitude", value: "\(lon)"),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            .init(name: "forecast_days", value: "2"), .init(name: "timezone", value: "auto"),
            .init(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius"),
        ]
        guard let url = c.url else { return }
        if !named, place.isEmpty || (lastLocation.map { $0.distance(from: loc) > 5000 } ?? true) {
            CLGeocoder().reverseGeocodeLocation(loc) { marks, _ in
                let name = marks?.first?.locality ?? marks?.first?.name ?? ""
                Task { @MainActor in
                    self.place = name
                    if var w = self.weather { w.place = name; self.weather = w }
                }
            }
        }
        lastLocation = loc
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any],
                  let temp = current["temperature_2m"] as? Double,
                  let code = current["weather_code"] as? Int
            else {
                if weather == nil { problem[.weather] = "Weather isn\u{2019}t available right now" }
                return
            }
            let isDay = (current["is_day"] as? Int ?? 1) == 1
            let daily = json["daily"] as? [String: Any]
            let high = (daily?["temperature_2m_max"] as? [Double])?.first ?? temp
            let low = (daily?["temperature_2m_min"] as? [Double])?.first ?? temp

            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            if let tz = json["timezone"] as? String { f.timeZone = TimeZone(identifier: tz) }
            let sunrise = (daily?["sunrise"] as? [String])?.first.flatMap { f.date(from: $0) }
            let sunset = (daily?["sunset"] as? [String])?.first.flatMap { f.date(from: $0) }

            var hours: [(Date, Int, String)] = []
            if let hourly = json["hourly"] as? [String: Any],
               let times = hourly["time"] as? [String],
               let temps = hourly["temperature_2m"] as? [Double],
               let codes = hourly["weather_code"] as? [Int] {
                let days = hourly["is_day"] as? [Int] ?? []
                let now = Date()
                for i in times.indices where i < temps.count && i < codes.count {
                    guard let t = f.date(from: times[i]), t > now else { continue }
                    let day = i < days.count ? days[i] == 1 : true
                    hours.append((t, Int(temps[i].rounded()), Self.symbol(codes[i], day: day)))
                    if hours.count == 4 { break }
                }
            }
            weather = Weather(place: place, temperature: Int(temp.rounded()), high: Int(high.rounded()),
                              low: Int(low.rounded()), symbol: Self.symbol(code, day: isDay),
                              summary: Self.summary(code), hours: hours, code: code, sunrise: sunrise, sunset: sunset)
            weatherFetchedAt = Date()
            problem[.weather] = nil
        }
    }

    /// WMO weather codes, as Open-Meteo reports them.
    static func symbol(_ code: Int, day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func summary(_ code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Cloudy"
        case 45, 48: return "Fog"
        case 51...57: return "Drizzle"
        case 61...67: return "Rain"
        case 80...82: return "Showers"
        case 71...77, 85, 86: return "Snow"
        case 95...99: return "Thunderstorms"
        default: return "—"
        }
    }

    // MARK: Calendar

    private func refreshEvents() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined:
            store.requestFullAccessToEvents { granted, _ in
                Task { @MainActor in
                    if granted { self.refreshEvents() } else { self.problem[.calendar] = "Calendar access is off" }
                }
            }
        case .fullAccess, .authorized:
            // The Calendar query runs off the main thread so it never stalls a swipe.
            nonisolated(unsafe) let store = self.store
            Task.detached(priority: .userInitiated) {
                let now = Date()
                let end = Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.startOfDay(for: now))!
                let found = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
                    .filter { !$0.isAllDay || Calendar.current.isDateInToday($0.startDate) }
                    .sorted { $0.startDate < $1.startDate }
                    .prefix(6)
                let items = found.map { e in
                    Item(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Event",
                         detail: GlanceModel.when(e), color: Color(nsColor: e.calendar?.color ?? .systemBlue))
                }
                await MainActor.run {
                    if self.events != items { self.events = items }
                    self.problem[.calendar] = nil
                }
            }
        default:
            problem[.calendar] = "Calendar access is off"
        }
    }

    nonisolated private static func when(_ e: EKEvent) -> String {
        if e.isAllDay { return "All day" }
        let cal = Calendar.current
        let time = e.startDate.formatted(date: .omitted, time: .shortened)
        if e.startDate <= Date() { return "Now · until \(e.endDate.formatted(date: .omitted, time: .shortened))" }
        if cal.isDateInToday(e.startDate) { return time }
        if cal.isDateInTomorrow(e.startDate) { return "Tomorrow \(time)" }
        return e.startDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    // MARK: Reminders

    private func refreshReminders() {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .notDetermined:
            store.requestFullAccessToReminders { granted, _ in
                Task { @MainActor in
                    if granted { self.refreshReminders() } else { self.problem[.reminders] = "Reminders access is off" }
                }
            }
        case .fullAccess, .authorized:
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            store.fetchReminders(matching: predicate) { list in
                let endOfToday = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
                let all = list ?? []
                // Due today or overdue (soonest first), then ones with no date (newest first).
                let due = all.filter { ($0.dueDateComponents?.date).map { $0 < endOfToday } ?? false }
                    .sorted { ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture) }
                let undated = all.filter { $0.dueDateComponents?.date == nil }
                    .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
                let items: [Item] = (due + undated)
                    .prefix(6)
                    .map { r in
                        Item(id: r.calendarItemIdentifier, title: r.title ?? "Reminder",
                             detail: Self.due(r), color: Color(nsColor: r.calendar?.color ?? .systemOrange))
                    }
                Task { @MainActor in
                    self.reminders = items
                    self.problem[.reminders] = nil
                }
            }
        default:
            problem[.reminders] = "Reminders access is off"
        }
    }

    /// Ticks a reminder off in the Reminders app.
    func complete(_ id: String) {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        r.isCompleted = true
        do {
            try store.save(r, commit: true)
            reminders.removeAll { $0.id == id }
        } catch {
            problem[.reminders] = "Couldn\u{2019}t mark it done"
        }
    }

    nonisolated private static func due(_ r: EKReminder) -> String {
        guard let date = r.dueDateComponents?.date else { return r.calendar?.title ?? "" }
        let cal = Calendar.current
        let hasTime = r.dueDateComponents?.hour != nil
        if date < Date() && !cal.isDateInToday(date) { return "Overdue" }
        if cal.isDateInToday(date) { return hasTime ? "Today \(date.formatted(date: .omitted, time: .shortened))" : "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// Opens Apple's Weather app, then folds the island away.
    var onOpenedApp: (() -> Void)?

    func openWeatherApp() {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather")
            ?? URL(fileURLWithPath: "/System/Applications/Weather.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        onOpenedApp?()
    }

        func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

// MARK: - View

struct GlanceView: View {
    /// The tallest the panel gets (it shrinks when the island is short), so the clock column can be centred.
    static let height: CGFloat = 84
    @ObservedObject var model: GlanceModel
    /// How far the fingers have moved the pages during a swipe (points; negative = towards the next page).
    @State private var drag: CGFloat = 0
    @State private var lastStep: CGFloat = 0
    @State private var wheelLock = Date.distantPast

    private var index: Int { model.pages.firstIndex(of: model.page) ?? 0 }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // All pages stay built, stacked one under another; the stack slides to follow the fingers, then
            // springs onto a page. Nothing is rebuilt or fetched during a swipe.
            GeometryReader { geo in
                let h = max(1, geo.size.height)
                VStack(spacing: 0) {
                    ForEach(model.pages, id: \.self) { p in
                        // Each page sits in the middle of its slot, so it lines up with the dividers.
                        page(p)
                            .frame(width: geo.size.width, height: h, alignment: .leading)
                            .clipped()
                    }
                }
                .offset(y: -CGFloat(index) * h + drag)
                .frame(width: geo.size.width, height: h, alignment: .top)
                .overlay { GlanceSwipeCatcher { up, phase in swiped(up, phase: phase, height: h) } }
            }
            .clipped()
            .contentShape(Rectangle())
            // Which page is showing: `GlancePageDots`, drawn over the divider beside this column.
        }
        .onAppear { model.refresh(); model.preload(); cityText = model.city }
    }

    @ViewBuilder private func page(_ p: GlanceModel.Page) -> some View {
        switch p {
        case .weather: weather
        case .limits:
            VStack(alignment: .leading, spacing: 8) {
                LimitsRow(app: .claude, limits: model.claudeLimits,
                          missing: model.claudeLimits == nil ? UsageLimits.claudeMissingText(UsageLimits.claudeSetupState()) : "")
                LimitsRow(app: .chatGPT, limits: model.codexLimits,
                          missing: "Use Codex once to see your limits")
            }
            .padding(.trailing, 2)
        case .calendar: list(model.events, symbol: "calendar", empty: "Nothing else today", page: .calendar,
                             pane: "Privacy_Calendars")
        case .reminders: list(model.reminders, symbol: "checklist", empty: "No reminders", page: .reminders,
                              pane: "Privacy_Reminders")
        }
    }

    private static let snap = Animation.interactiveSpring(response: 0.34, dampingFraction: 0.86, blendDuration: 0.1)

    /// Trackpad: the pages follow the fingers (with a rubber band past the first and last page), then spring onto
    /// the next page if the swipe went a quarter of the way or was a flick, otherwise back. Mouse wheel: one page
    /// per notch.
    private func swiped(_ up: CGFloat, phase: GlanceSwipeCatcher.Phase, height h: CGFloat) {
        let count = model.pages.count
        switch phase {
        case .changed:
            lastStep = up
            let atEdge = (drag - up > 0 && index == 0) || (drag - up < 0 && index == count - 1)
            drag -= atEdge ? up * 0.3 : up
            drag = max(-h, min(h, drag))
        case .ended:
            var target = index
            if drag < -h * 0.25 || lastStep > 6 { target = min(count - 1, index + 1) }
            else if drag > h * 0.25 || lastStep < -6 { target = max(0, index - 1) }
            // Keep the pages where the fingers left them while the page changes, then spring home.
            let moved = CGFloat(target - index) * h
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                drag += moved
                model.show(model.pages[target])
            }
            withAnimation(Self.snap) { drag = 0 }
            lastStep = 0
        case .wheel:
            guard Date() > wheelLock else { return }
            let target = up > 0 ? min(count - 1, index + 1) : max(0, index - 1)
            guard target != index else { return }
            wheelLock = Date().addingTimeInterval(0.35)
            withAnimation(Self.snap) { model.show(model.pages[target]) }
        }
    }

    @State private var cityText = ""

    @ViewBuilder private var weather: some View {
        if let w = model.weather {
            // Sized to stay inside its card: the temperature and the place on one row, the next four hours spread
            // evenly across the card under it.
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 4) {
                    Image(systemName: w.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 15))
                    Text("\(w.temperature)°")
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .fixedSize()
                    Spacer(minLength: 2)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("H:\(w.high)° L:\(w.low)°")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        if !w.place.isEmpty {
                            HStack(spacing: 2) {
                                Image(systemName: "location.fill").font(.system(size: 6))
                                Text(w.place)
                            }
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .minimumScaleFactor(0.7)
                }
                .frame(height: 28)
                HStack(spacing: 0) {
                    ForEach(Array(w.hours.enumerated()), id: \.offset) { _, h in
                        VStack(spacing: 1) {
                            Text(h.time.formatted(.dateTime.hour()))
                                .font(.system(size: 7, weight: .medium)).foregroundStyle(.white.opacity(0.4))
                            Image(systemName: h.symbol).symbolRenderingMode(.multicolor).font(.system(size: 9))
                                .frame(height: 11)
                            Text("\(h.temperature)°").font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .minimumScaleFactor(0.8)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { model.openWeatherApp() }
            .help("Open Weather")
        } else if let why = model.problem[.weather] {
            VStack(alignment: .leading, spacing: 4) {
                header("location.slash", why, detail: "Type a city, or allow Location")
                HStack(spacing: 4) {
                    TextField("City", text: $cityText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10))
                        .frame(width: 80)
                        .onSubmit { model.setCity(cityText) }
                    Button("Settings") { model.openPrivacy("Privacy_LocationServices") }
                        .buttonStyle(.plain)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        } else {
            header("cloud.sun", "Weather", detail: "Loading\u{2026}")
        }
    }

    private func list(_ items: [GlanceModel.Item], symbol: String, empty: String, page: GlanceModel.Page,
                      pane: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let why = model.problem[page] {
                problemView(why, symbol: symbol, pane: pane)
            } else if items.isEmpty {
                header(symbol, page == .calendar ? "Calendar" : "Reminders", detail: empty)
            } else {
                // The next item stands out; the ones after it are small and dim, one line each.
                ForEach(Array(items.prefix(3).enumerated()), id: \.element.id) { index, item in
                    let lead = index == 0
                    HStack(alignment: lead ? .top : .center, spacing: 6) {
                        if page == .reminders {
                            // Click the circle to tick it off.
                            Button { model.complete(item.id) } label: {
                                Image(systemName: "circle").font(.system(size: lead ? 13 : 9)).foregroundStyle(item.color)
                            }
                            .buttonStyle(.plain)
                            .help("Mark as done")
                        } else {
                            Capsule().fill(item.color).frame(width: 3, height: lead ? 30 : 11)
                        }
                        if lead {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                Text(item.detail).font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                            }
                        } else {
                            (Text(item.title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                             + Text("  \(item.detail)").font(.system(size: 8)).foregroundStyle(.white.opacity(0.4)))
                        }
                    }
                    .lineLimit(1)
                }
            }
        }
    }

    private func header(_ symbol: String, _ title: String, detail: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                Text(detail).font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func problemView(_ why: String, symbol: String, pane: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            header(symbol, why, detail: "Allow it in System Settings")
            Button("Open Settings") { model.openPrivacy(pane) }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 8)
                .frame(height: 18)
                .background(Capsule().fill(.white.opacity(0.12)))
        }
    }

}

/// Which glance page is showing, as a column of dots. It sits on the divider right of the clock column,
/// centred top to bottom, so it never covers the page's text.
struct GlancePageDots: View {
    @ObservedObject var model: GlanceModel

    var body: some View {
        VStack(spacing: 3) {
            ForEach(model.pages, id: \.self) { p in
                Capsule()
                    .fill(.white.opacity(p == model.page ? 0.85 : 0.25))
                    .frame(width: 3, height: p == model.page ? 10 : 4)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .background(Capsule().fill(.black))   // breaks the divider line behind the dots
        .animation(.easeOut(duration: 0.2), value: model.page)
    }
}

/// Catches vertical two-finger swipes and wheel turns over the glance area (momentum is ignored: the page springs
/// on its own). Clicks pass through.
struct GlanceSwipeCatcher: NSViewRepresentable {
    enum Phase { case changed, ended, wheel }
    let onScroll: (CGFloat, Phase) -> Void

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, Phase) -> Void)?
        private var tracking = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }

        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase.isEmpty else { return }
            let raw = event.scrollingDeltaY
            let dy = event.isDirectionInvertedFromDevice ? -raw : raw
            if !event.hasPreciseScrollingDeltas {
                if raw != 0 { onScroll?(dy, .wheel) }
                return
            }
            if event.phase.contains(.began) {
                // Only claim swipes that start mostly vertical.
                tracking = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
            }
            guard tracking else { return }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                tracking = false
                onScroll?(0, .ended)
            } else if raw != 0 {
                onScroll?(dy, .changed)
            }
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }
}
