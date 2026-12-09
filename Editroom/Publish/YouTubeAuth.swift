import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// Signing in to YouTube with Google, as Google asks desktop apps to: the person signs in in their own browser,
/// Google sends them back to a one-time address on this Mac (127.0.0.1, any free port), and the code it brings is
/// swapped for tokens (with PKCE, so a code caught on the way is no use to anyone else). The refresh token is kept
/// in the Keychain; access tokens only in memory.
///
/// Uses the person's own Google Cloud project: an OAuth client of type "Desktop app", with the YouTube Data API v3
/// turned on. Its id and secret are entered once in the upload sheet (Google says a desktop client's secret isn't
/// secret; it's kept in the Keychain anyway).
@MainActor
final class YouTubeAuth: ObservableObject {
    static let shared = YouTubeAuth()

    /// Uploading, and adding captions and thumbnails (captions need force-ssl).
    static let scopes = ["https://www.googleapis.com/auth/youtube.upload", "https://www.googleapis.com/auth/youtube.force-ssl"]

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var signedIn = false
    /// The channel signed in to, once known.
    @Published private(set) var channelName: String?
    @Published private(set) var signingIn = false

    private var accessToken: String?
    private var expires = Date.distantPast
    private var listener: NWListener?

    private static let clientIDKey = "youtubeClientID"

    var clientID: String {
        get { UserDefaults.standard.string(forKey: Self.clientIDKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIDKey); objectWillChange.send() }
    }
    var clientSecret: String {
        get { Keychain.read("client_secret") ?? "" }
        set { Keychain.write(newValue.trimmingCharacters(in: .whitespacesAndNewlines), "client_secret"); objectWillChange.send() }
    }
    var hasClient: Bool { !clientID.isEmpty && !clientSecret.isEmpty }

    private init() {
        signedIn = Keychain.read("refresh_token") != nil
        if signedIn { Task { await self.loadChannel() } }
    }

    // MARK: Signing in

    /// Opens Google's sign-in in the browser and waits for the person to finish there.
    func signIn() async throws {
        guard hasClient else { throw Failure(message: "Enter your Google OAuth client ID and secret first.") }
        signingIn = true
        defer { signingIn = false; listener?.cancel(); listener = nil }

        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        let (port, codeTask) = try await listen(state: state)
        let redirect = "http://127.0.0.1:\(port)"

        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
        ]
        NSWorkspace.shared.open(c.url!)

        let code = try await codeTask.value
        let tokens = try await tokenRequest([
            "code": code, "client_id": clientID, "client_secret": clientSecret, "redirect_uri": redirect,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = tokens["refresh_token"] as? String else {
            throw Failure(message: "Google didn't give a lasting sign-in. Remove Editroom's access in your Google account and try again.")
        }
        Keychain.write(refresh, "refresh_token")
        take(tokens)
        signedIn = true
        await loadChannel()
        NSApp.activate(ignoringOtherApps: true)
    }

    func signOut() {
        if let token = Keychain.read("refresh_token") {
            var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Self.form(["token": token])
            URLSession.shared.dataTask(with: r).resume()
        }
        Keychain.delete("refresh_token")
        accessToken = nil
        expires = .distantPast
        signedIn = false
        channelName = nil
    }

    /// A working access token, refreshed when it's about to run out.
    func token() async throws -> String {
        if let accessToken, expires.timeIntervalSinceNow > 60 { return accessToken }
        guard let refresh = Keychain.read("refresh_token") else { throw Failure(message: "Sign in to YouTube first.") }
        let tokens: [String: Any]
        do {
            tokens = try await tokenRequest(["refresh_token": refresh, "client_id": clientID, "client_secret": clientSecret, "grant_type": "refresh_token"])
        } catch let f as Failure where f.message.contains("invalid_grant") {
            // Revoked, or expired (a project in Testing has its sign-ins end after 7 days).
            Keychain.delete("refresh_token")
            signedIn = false
            throw Failure(message: "The YouTube sign-in has ended. Sign in again.")
        }
        take(tokens)
        guard let accessToken else { throw Failure(message: "Google didn't give an access token.") }
        return accessToken
    }

    private func take(_ tokens: [String: Any]) {
        accessToken = tokens["access_token"] as? String
        let life = (tokens["expires_in"] as? Double) ?? (tokens["expires_in"] as? Int).map(Double.init) ?? 3600
        expires = Date().addingTimeInterval(life)
    }

    private func loadChannel() async {
        guard let token = try? await token(),
              let url = URL(string: "https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true") else { return }
        var r = URLRequest(url: url)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]], let snippet = items.first?["snippet"] as? [String: Any] else { return }
        channelName = snippet["title"] as? String
    }

    private func tokenRequest(_ fields: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Self.form(fields)
        let (data, response) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let error = json["error"] as? String ?? "error"
            let detail = json["error_description"] as? String ?? ""
            throw Failure(message: "Google sign-in failed (\(error)) \(detail)".trimmingCharacters(in: .whitespaces))
        }
        return json
    }

    // MARK: The one-time address

    /// Listens on 127.0.0.1 for Google sending the browser back. Returns the port, and the code once it comes.
    private func listen(state: String) async throws -> (UInt16, Task<String, Error>) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        var codeContinuation: CheckedContinuation<String, Error>?
        let codeTask = Task<String, Error> {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in codeContinuation = c }
            } onCancel: { listener.cancel() }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { ready in
            var resumed = false
            listener.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    if !resumed, let p = listener.port?.rawValue { resumed = true; ready.resume(returning: p) }
                case .failed(let e):
                    if !resumed { resumed = true; ready.resume(throwing: e) }
                    codeContinuation?.resume(throwing: e); codeContinuation = nil
                case .cancelled:
                    codeContinuation?.resume(throwing: Failure(message: "Sign-in was stopped.")); codeContinuation = nil
                default: break
                }
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: .main)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let result = Self.readRedirect(request, state: state)
                    let page = result.code != nil
                        ? "Signed in. You can close this tab and go back to Editroom."
                        : "Sign-in didn't finish: \(result.error ?? "no code"). You can close this tab."
                    let body = "<html><body style=\"font: 15px -apple-system; padding: 40px\">\(page)</body></html>"
                    let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    // A browser's other requests (a favicon) carry neither; wait for the real one.
                    if let code = result.code {
                        codeContinuation?.resume(returning: code); codeContinuation = nil
                    } else if let error = result.error {
                        codeContinuation?.resume(throwing: Failure(message: "Google sign-in: \(error)")); codeContinuation = nil
                    }
                }
            }
            listener.start(queue: .main)
        }
        return (port, codeTask)
    }

    /// The code (or error) in the browser's request back from Google, if its state matches.
    nonisolated static func readRedirect(_ request: String, state: String) -> (code: String?, error: String?) {
        guard let line = request.split(separator: "\r\n").first, line.hasPrefix("GET ") else { return (nil, nil) }
        let path = line.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""
        guard let items = URLComponents(string: "http://127.0.0.1" + path)?.queryItems else { return (nil, nil) }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") { return (nil, error) }
        guard let code = value("code") else { return (nil, nil) }
        guard value("state") == state else { return (nil, "the sign-in didn't match (state)") }
        return (code, nil)
    }

    nonisolated static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .sorted().joined(separator: "&").utf8)
    }

    nonisolated static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var g = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in chars.randomElement(using: &g)! })
    }
}

extension Data {
    /// Base64 for URLs, without padding (PKCE's code challenge).
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Editroom's YouTube secrets in the login Keychain.
enum Keychain {
    static let service = "Editroom YouTube"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, _ account: String) {
        guard !value.isEmpty else { return delete(account) }
        let data = Data(value.utf8)
        if SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
