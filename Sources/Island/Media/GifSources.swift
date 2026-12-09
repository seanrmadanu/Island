import CryptoKit
import Foundation

/// Where song GIFs come from. Every source hands back items in GIPHY's shape (id, title, slug, url, images...),
/// so the relevance filter, meme check and 3-GIF cap work the same whichever one answered.
protocol GifSource: Sendable {
    /// "GIPHY", "KLIPY": also the label on the "Open on …" button.
    var name: String { get }
    /// The preference that holds this source's key.
    var keyName: String { get }
    /// `page` 0 is the first 24–25 results, 1 the next, and so on.
    func search(_ q: String, key: String, page: Int) async -> GifSearchResult
}

enum GifSearchResult {
    case items([[String: Any]])
    /// The source's rate limit was hit (HTTP 429).
    case limited
    case failure(String)
}

struct GiphySource: GifSource {
    let name = "GIPHY"
    let keyName = "giphyAPIKey"

    func search(_ q: String, key: String, page: Int) async -> GifSearchResult {
        var c = URLComponents(string: "https://api.giphy.com/v1/gifs/search")!
        c.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "q", value: q),
                        URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "offset", value: "\(page * 25)"),
                        URLQueryItem(name: "rating", value: "pg-13")]
        guard let url = c.url else { return .failure("Couldn\u{2019}t search GIPHY.") }
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { return .failure("GIPHY didn\u{2019}t accept the key.") }
            if status == 429 { return .limited }
            guard status == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["data"] as? [[String: Any]] else {
                return .failure("GIPHY sent an unexpected answer (\(status)).")
            }
            return .items(items.map { var i = $0; i["source"] = "giphy"; return i })
        } catch {
            return .failure("Couldn\u{2019}t reach GIPHY.")
        }
    }
}

/// KLIPY (klipy.com): `GET api.klipy.com/api/v1/{key}/gifs/search?q=&page=&per_page=&customer_id=&locale=`.
/// The answer is `{result, data: {data: [{id, title, slug, file: {hd|md|sm|xs: {gif|webp|mp4: {url, width, height}}}}]}}`.
/// Test keys allow 100 calls an hour; production keys are unlimited.
struct KlipySource: GifSource {
    let name = "KLIPY"
    let keyName = "klipyAPIKey"

    /// KLIPY asks for a per-user id; a random one made once on this Mac (nothing personal in it).
    private static var customerID: String {
        let d = UserDefaults.standard
        if let id = d.string(forKey: "klipyCustomerID") { return id }
        let id = UUID().uuidString
        d.set(id, forKey: "klipyCustomerID")
        return id
    }

    func search(_ q: String, key: String, page: Int) async -> GifSearchResult {
        guard let safeKey = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              var c = URLComponents(string: "https://api.klipy.com/api/v1/\(safeKey)/gifs/search")
        else { return .failure("Couldn\u{2019}t search KLIPY.") }
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "page", value: "\(page + 1)"),
                        URLQueryItem(name: "per_page", value: "24"),
                        URLQueryItem(name: "customer_id", value: Self.customerID),
                        URLQueryItem(name: "locale", value: "en")]
        guard let url = c.url else { return .failure("Couldn\u{2019}t search KLIPY.") }
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 || status == 404 { return .failure("KLIPY didn\u{2019}t accept the key.") }
            if status == 429 { return .limited }
            guard status == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let page = json["data"] as? [String: Any],
                  let items = page["data"] as? [[String: Any]] else {
                return .failure("KLIPY sent an unexpected answer (\(status)).")
            }
            return .items(items.compactMap(Self.giphyShaped))
        } catch {
            return .failure("Couldn\u{2019}t reach KLIPY.")
        }
    }

    /// One KLIPY item in GIPHY's shape, so the rest of the code doesn't care where it came from.
    static func giphyShaped(_ item: [String: Any]) -> [String: Any]? {
        guard let file = item["file"] as? [String: Any] else { return nil }   // ads have "content" instead of "file"
        func format(_ size: String, _ kind: String) -> [String: Any]? {
            ((file[size] as? [String: Any])?[kind] as? [String: Any]).flatMap { $0["url"] is String ? $0 : nil }
        }
        guard let anim = format("sm", "gif") ?? format("md", "gif") ?? format("xs", "gif") else { return nil }
        let still = format("sm", "jpg") ?? format("xs", "jpg") ?? format("sm", "webp")
        let rawID = (item["id"] as? NSNumber)?.stringValue ?? (item["id"] as? String) ?? (item["slug"] as? String) ?? ""
        guard !rawID.isEmpty else { return nil }
        let slug = item["slug"] as? String ?? ""
        func dims(_ f: [String: Any]) -> [String: Any] {
            ["url": f["url"] as? String ?? "",
             "width": (f["width"] as? NSNumber)?.stringValue ?? "100",
             "height": (f["height"] as? NSNumber)?.stringValue ?? "100"]
        }
        var images: [String: Any] = ["fixed_height_small": dims(anim)]
        if let still { images["fixed_height_small_still"] = dims(still) }
        return ["id": "klipy-\(rawID)", "title": item["title"] as? String ?? "", "slug": slug,
                "url": slug.isEmpty ? "https://klipy.com" : "https://klipy.com/gifs/\(slug)",
                "images": images, "source": "klipy"]
    }
}

/// GIPHY first; KLIPY when GIPHY's hourly limit is hit (until the next hour) or when asked directly.
/// Every answer is kept on disk for 7 days, so the same search never calls the API twice in a week,
/// and identical searches running at the same time share one call.
@MainActor
enum GifSearch {
    static let giphy = GiphySource()
    static let klipy = KlipySource()
    private static let ttl: TimeInterval = 7 * 24 * 3600
    /// GIPHY said 429: skip it until this time (the top of the next hour).
    private static var giphyBlockedUntil: Date?
    private static var inflight: [String: Task<GifSearchResult, Never>] = [:]

    static func key(_ s: GifSource) -> String? {
        let k = UserDefaults.standard.string(forKey: s.keyName) ?? ""
        return k.isEmpty ? nil : k
    }

    static var hasKlipy: Bool { key(klipy) != nil }

    /// Search with fallback: GIPHY (unless it's rate-limited), then KLIPY. `giphyKey` is the GIPHY key in use.
    static func fetch(_ q: String, giphyKey: String, page: Int = 0) async -> SongGifs.Fetched {
        if let blocked = giphyBlockedUntil, Date() < blocked {
            if let r = await fromKlipy(q, page: page) { return r }
            return .failure("GIPHY\u{2019}s hourly limit was reached. Try again later.")
        }
        giphyBlockedUntil = nil
        switch await cached(giphy, q, key: giphyKey, page: page) {
        case .items(let items): return .items(items)
        case .failure(let why): return .failure(why)
        case .limited:
            let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0, second: 5),
                                                 matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
            giphyBlockedUntil = next
            NSLog("SongGifs: GIPHY hourly limit reached; using KLIPY until %@", next.formatted(date: .omitted, time: .shortened))
            if let r = await fromKlipy(q, page: page) { return r }
            return .failure("GIPHY\u{2019}s hourly limit was reached. Try again later.")
        }
    }

    /// KLIPY only (nil when there's no KLIPY key).
    static func fromKlipy(_ q: String, page: Int = 0) async -> SongGifs.Fetched? {
        guard let k = key(klipy) else { return nil }
        switch await cached(klipy, q, key: k, page: page) {
        case .items(let items): return .items(items)
        case .limited: return .failure("KLIPY\u{2019}s hourly limit was reached too. Try again later.")
        case .failure(let why): return .failure(why)
        }
    }

    // MARK: Disk cache

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Island/gif-search-cache", isDirectory: true)
    }

    private static func file(_ s: GifSource, _ q: String, page: Int) -> URL {
        let h = SHA256.hash(data: Data("\(s.name)|\(SongGifs.norm(q))\(page > 0 ? "|p\(page)" : "")".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(s.name.lowercased())-\(h).json")
    }

    private static func cached(_ s: GifSource, _ q: String, key: String, page: Int = 0) async -> GifSearchResult {
        let f = file(s, q, page: page)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
           let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < ttl,
           let data = try? Data(contentsOf: f),
           let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return .items(items)
        }
        let id = f.lastPathComponent
        if let running = inflight[id] { return await running.value }
        let task = Task { await s.search(q, key: key, page: page) }
        inflight[id] = task
        let r = await task.value
        inflight[id] = nil
        if case .items(let items) = r, let data = try? JSONSerialization.data(withJSONObject: items) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: f)
        }
        return r
    }
}

/// ~/Library/Logs/Island-gifs.log: one line per song stage (what was searched, how long, what was kept). No keys.
enum GifLog {
    static let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Island-gifs.log")
    private static let queue = DispatchQueue(label: "island.giflog")
    nonisolated(unsafe) private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
