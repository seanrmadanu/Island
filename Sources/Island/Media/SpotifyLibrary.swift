import AppKit
import CryptoKit
import Network
import Security
import SwiftUI

/// Saves the Spotify song playing now to Liked Songs (and checks whether it's there), through Spotify's Web API.
///
/// Sign-in is OAuth Authorization Code with PKCE: no client secret. Sean creates his own app on Spotify's developer
/// dashboard and pastes its Client ID into settings; "Connect Spotify" opens Spotify's own sign-in page in the
/// browser, and a one-shot listener on 127.0.0.1:43821 catches the redirect. Tokens live in the Keychain.
@MainActor
final class SpotifyLibrary: ObservableObject {
    static let shared = SpotifyLibrary()

    static let port: UInt16 = 43821
    static let redirectURI = "http://127.0.0.1:43821/callback"
    static let scopes = "user-library-read user-library-modify"
    private static let clientIDName = "spotifyClientID"

    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var problem: String?
    /// Liked or not, per track URI ("spotify:track:…"), as last seen.
    @Published private(set) var liked: [String: Bool] = [:]
    private var checking = Set<String>()

    weak var hub: IslandHub?

    private struct Tokens: Codable { var access: String; var refresh: String; var expiry: Date }
    private var tokens: Tokens? { didSet { connected = tokens != nil } }
    private var listener: NWListener?

    private init() {
        tokens = Keychain.load().flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
        connected = tokens != nil
    }

    var clientID: String { UserDefaults.standard.string(forKey: Self.clientIDName) ?? "" }
    var hasClientID: Bool { !clientID.isEmpty }

    func setClientID(_ id: String) {
        UserDefaults.standard.set(id.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIDName)
        objectWillChange.send()
    }

    // MARK: Sign-in

    /// Opens Spotify's sign-in page; the redirect comes back to the local listener.
    func connect() {
        guard hasClientID else { problem = "Paste your Spotify Client ID first."; return }
        problem = nil
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        guard startListener(verifier: verifier, state: state) else { return }
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
        ]
        connecting = true
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    func disconnect() {
        tokens = nil
        Keychain.delete()
        liked = [:]
    }

    private func startListener(verifier: String, state: String) -> Bool {
        listener?.cancel()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else {
            problem = "Couldn\u{2019}t listen on port \(Self.port). Is another app using it?"
            return false
        }
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let line = request.components(separatedBy: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let items = URLComponents(string: "http://127.0.0.1\(path)")?.queryItems ?? []
                func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
                let isCallback = path.hasPrefix("/callback")
                let ok = isCallback && value("state") == state && value("code") != nil
                let body = ok ? "Island is connected to Spotify. You can close this tab."
                    : (isCallback ? "Spotify sign-in didn\u{2019}t finish (\(value("error") ?? "unexpected reply")). You can close this tab and try again in Island." : "")
                let html = "<html><body style=\"font:16px -apple-system;padding:40px\">\(body)</body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
                guard isCallback else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.listener?.cancel()
                    self.listener = nil
                    if ok, let code = value("code") {
                        await self.exchange(code: code, verifier: verifier)
                    } else {
                        self.connecting = false
                        self.problem = "Spotify sign-in didn\u{2019}t finish (\(value("error") ?? "unexpected reply"))."
                    }
                }
            }
        }
        l.start(queue: .main)
        listener = l
        // Give up waiting after 5 minutes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self, weak l] in
            guard let self, let l, self.listener === l else { return }
            l.cancel(); self.listener = nil; self.connecting = false
        }
        return true
    }

    private func exchange(code: String, verifier: String) async {
        let r = await tokenRequest([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "client_id": clientID, "code_verifier": verifier,
        ], keepRefresh: nil)
        connecting = false
        if let r {
            save(r)
            problem = nil
            hub?.notify(symbol: "checkmark.circle.fill", tint: .green, text: "Connected to Spotify")
        }
    }

    /// A valid access token, refreshed when it's about to expire. nil when not connected.
    private func accessToken() async -> String? {
        guard let t = tokens else { return nil }
        if t.expiry.timeIntervalSinceNow > 60 { return t.access }
        guard let r = await tokenRequest(["grant_type": "refresh_token", "refresh_token": t.refresh, "client_id": clientID],
                                         keepRefresh: t.refresh) else { return nil }
        save(r)
        return r.access
    }

    private func save(_ t: Tokens) {
        tokens = t
        if let data = try? JSONEncoder().encode(t) { Keychain.save(data) }
    }

    private func tokenRequest(_ form: [String: String], keepRefresh: String?) async -> Tokens? {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: req) else {
            problem = "Couldn\u{2019}t reach Spotify."
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200, let access = json["access_token"] as? String else {
            let err = json["error"] as? String ?? "\(status)"
            if err == "invalid_grant" { disconnect(); problem = "Spotify sign-in expired. Connect again." }
            else { problem = "Spotify said: \(json["error_description"] as? String ?? err)" }
            return nil
        }
        let refresh = json["refresh_token"] as? String ?? keepRefresh ?? ""
        let expires = (json["expires_in"] as? Double) ?? 3600
        return Tokens(access: access, refresh: refresh, expiry: Date().addingTimeInterval(expires))
    }

    // MARK: Library

    /// Looks up whether the track is in Liked Songs (once per track, unless `force`).
    func check(_ uri: String, force: Bool = false) {
        guard connected, uri.hasPrefix("spotify:track:"), force || liked[uri] == nil, !checking.contains(uri) else { return }
        checking.insert(uri)
        Task {
            defer { checking.remove(uri) }
            guard let (data, status) = await call("GET", path: "/me/library/contains", uri: uri), status == 200,
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Bool], let v = arr.first else { return }
            liked[uri] = v
        }
    }

    /// Likes or un-likes right away on screen, then asks Spotify; goes back if Spotify says no.
    func toggle(_ uri: String, title: String) {
        guard connected else { hub?.open(.tool("song-gifs")); return }
        guard uri.hasPrefix("spotify:track:") else { problem = "This isn\u{2019}t a song Spotify can save (a podcast or local file?)."; return }
        let was = liked[uri] ?? false
        let now = !was
        liked[uri] = now
        Task {
            let r = await call(now ? "PUT" : "DELETE", path: "/me/library", uri: uri)
            if let r, (200..<300).contains(r.1) {
                problem = nil
                if now { hub?.notify(symbol: "heart.fill", tint: .green, text: "Liked \(title)") }
            } else {
                liked[uri] = was
                if problem == nil { problem = "Spotify didn\u{2019}t save it (\(r.map { String($0.1) } ?? "no connection"))." }
                hub?.notify(symbol: "heart.slash", tint: .orange, text: "Couldn\u{2019}t like \(title) on Spotify")
            }
        }
    }

    private func call(_ method: String, path: String, uri: String) async -> (Data, Int)? {
        guard let token = await accessToken() else { return nil }
        var c = URLComponents(string: "https://api.spotify.com/v1\(path)")!
        c.queryItems = [URLQueryItem(name: "uris", value: uri)]
        var req = URLRequest(url: c.url!, timeoutInterval: 8)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { return nil }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { tokens?.expiry = .distantPast }        // refresh next time
        if status == 403 { problem = "Spotify refused (403). Is your account added under User Management in your Spotify app?" }
        return (data, status)
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var g = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in chars[Int(g.next() % UInt64(chars.count))] })
    }

    /// The tokens, in the login Keychain (this Mac only).
    private enum Keychain {
        static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                           kSecAttrService as String: "Island Spotify", kSecAttrAccount as String: "tokens"]
        // Not under the unit tests (see `Secrets.keychainAllowed`).
        static func load() -> Data? {
            guard Secrets.keychainAllowed else { return nil }
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: AnyObject?
            return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
        }
        static func save(_ data: Data) {
            guard Secrets.keychainAllowed else { return }
            if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
                var q = query
                q[kSecValueData as String] = data
                q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                SecItemAdd(q as CFDictionary, nil)
            }
        }
        static func delete() { if Secrets.keychainAllowed { SecItemDelete(query as CFDictionary) } }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The Spotify part of the music settings: Client ID, the exact redirect URI to add, and Connect / Disconnect.
struct SpotifySettings: View {
    @ObservedObject var spotify = SpotifyLibrary.shared
    @State private var clientID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Spotify likes").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            SettingRow(label: "Client ID") {
                TextField(spotify.hasClientID ? "Saved. Paste a new one to replace it" : "Paste your app\u{2019}s Client ID", text: $clientID)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .onSubmit { saveID() }
                PillButton(title: "Save", prominent: !clientID.isEmpty) { saveID() }
            }
            HStack(spacing: 6) {
                Text("Redirect URI:").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                Text(SpotifyLibrary.redirectURI).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.8))
                    .textSelection(.enabled)
                PillButton(title: "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(SpotifyLibrary.redirectURI, forType: .string)
                }
            }
            SettingRow(label: "Account") {
                if spotify.connected {
                    Label("Connected", systemImage: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(.green)
                    PillButton(title: "Disconnect") { spotify.disconnect() }
                } else {
                    PillButton(title: spotify.connecting ? "Waiting for Spotify\u{2026}" : "Connect Spotify",
                               prominent: spotify.hasClientID) { spotify.connect() }
                }
            }
            Text("Create an app at developer.spotify.com/dashboard (Web API), add the redirect URI above, paste its Client ID here, then Connect. The heart on the Spotify card saves songs to Liked Songs.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
            if let p = spotify.problem {
                Text(p).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveID() {
        guard !clientID.isEmpty else { return }
        spotify.setClientID(clientID)
        clientID = ""
    }
}
