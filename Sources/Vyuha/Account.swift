import CryptoKit
import Foundation
import Network
import Security

/// Where sign-in happens, as the sync server describes it.
struct ServerInfo {
    let clientID: String
    let scope: String
    let redirectURIs: [URL]
    let authorization: URL
    let token: URL
}

struct Tokens: Codable, Equatable {
    var access: String
    var refresh: String?
    var expires: Date
    /// Who signed in, to show in the window. Never sent anywhere.
    var name: String?
}

enum AccountError: LocalizedError {
    case badAddress
    case server(String)
    case signIn(String)
    case signedOut

    var errorDescription: String? {
        switch self {
        case .badAddress: return "Enter the sync server's address, starting with https://"
        case .server(let detail): return detail
        case .signIn(let detail): return "Sign-in did not finish: \(detail)"
        case .signedOut: return "Sign in again."
        }
    }
}

protocol TokenStore {
    func load(for server: URL) -> Tokens?
    func save(_ tokens: Tokens, for server: URL)
    func delete(for server: URL)
}

/// Tokens live in the login keychain, one item per server.
struct KeychainTokenStore: TokenStore {
    private func query(_ server: URL) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "systems.ak.vyuha.account",
         kSecAttrAccount: server.host ?? server.absoluteString]
    }

    func load(for server: URL) -> Tokens? {
        var query = query(server)
        query[kSecReturnData] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    func save(_ tokens: Tokens, for server: URL) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        SecItemDelete(query(server) as CFDictionary)
        var item = query(server)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    func delete(for server: URL) {
        SecItemDelete(query(server) as CFDictionary)
    }
}

/// The signed-in account: an OpenID Connect sign-in in the browser
/// (authorization code with PKCE, back to a port on this computer), and the
/// tokens it yields. Nothing about any particular server is built in: the
/// user gives the sync server's address, and the server says where to sign in.
@MainActor
final class Account: ObservableObject {
    @Published private(set) var server: URL?
    @Published private(set) var tokens: Tokens?
    @Published private(set) var isSigningIn = false

    private let defaults: UserDefaults
    private let store: TokenStore
    private let openBrowser: (URL) -> Void
    private var info: ServerInfo?
    private var refreshing: Task<String, Error>?

    private static let serverKey = "syncServer"

    init(defaults: UserDefaults = .standard, store: TokenStore = KeychainTokenStore(), openBrowser: @escaping (URL) -> Void) {
        self.defaults = defaults
        self.store = store
        self.openBrowser = openBrowser
        server = defaults.string(forKey: Self.serverKey).flatMap(Self.address)
        tokens = server.flatMap(store.load)
    }

    var isSignedIn: Bool { tokens != nil }

    /// https, or http to this computer only (for a server under test).
    static func address(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty, url.query == nil, url.fragment == nil else { return nil }
        let local = host == "localhost" || host == "127.0.0.1"
        return url.scheme == "https" || (url.scheme == "http" && local) ? url : nil
    }

    /// Changing the server signs out of the old one.
    func setServer(_ text: String) throws {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            signOut()
            server = nil
            defaults.removeObject(forKey: Self.serverKey)
            return
        }
        guard let url = Self.address(text) else { throw AccountError.badAddress }
        guard url != server else { return }
        signOut()
        server = url
        info = nil
        defaults.set(url.absoluteString, forKey: Self.serverKey)
        tokens = store.load(for: url)
    }

    func signOut() {
        if let server { store.delete(for: server) }
        tokens = nil
        refreshing?.cancel()
        refreshing = nil
    }

    // MARK: Signing in

    func signIn() async throws {
        guard let server else { throw AccountError.badAddress }
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }

        let info = try await describe(server)
        let receiver = try await LoopbackReceiver.listening(on: info.redirectURIs)
        defer { receiver.stop() }

        let verifier = Self.random(), state = Self.random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var components = URLComponents(url: info.authorization, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: info.clientID),
            URLQueryItem(name: "redirect_uri", value: receiver.redirectURI.absoluteString),
            URLQueryItem(name: "scope", value: info.scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        openBrowser(components.url!)

        let answer = try await receiver.callback(timeout: 300)
        guard answer["state"] == state else { throw AccountError.signIn("the reply did not match the request") }
        if let error = answer["error"] { throw AccountError.signIn(answer["error_description"] ?? error) }
        guard let code = answer["code"] else { throw AccountError.signIn("no code came back") }

        let granted = try await grant(info, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": receiver.redirectURI.absoluteString,
            "client_id": info.clientID, "code_verifier": verifier,
        ])
        tokens = granted
        store.save(granted, for: server)
    }

    /// A token good for at least the next half minute, refreshed if need be.
    /// `fresh` forces a refresh, for after the server has refused one.
    func accessToken(fresh: Bool = false) async throws -> String {
        guard let server, let tokens else { throw AccountError.signedOut }
        if !fresh, tokens.expires.timeIntervalSinceNow > 30 { return tokens.access }
        if let refreshing { return try await refreshing.value }
        guard let refresh = tokens.refresh else {
            signOut()
            throw AccountError.signedOut
        }
        let task = Task { () throws -> String in
            let info = try await self.describe(server)
            do {
                var renewed = try await self.grant(info, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": info.clientID])
                renewed.name = renewed.name ?? tokens.name
                self.tokens = renewed
                self.store.save(renewed, for: server)
                return renewed.access
            } catch AccountError.signIn {
                // The session has ended: only signing in again will do.
                self.signOut()
                throw AccountError.signedOut
            }
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    // MARK: Talking to the servers

    /// Asks the sync server where to sign in, and that place for its endpoints.
    private func describe(_ server: URL) async throws -> ServerInfo {
        if let info { return info }
        let about = try await Self.object(from: URLRequest(url: server.appendingPathComponent(".well-known/vyuha-sync")), what: "The sync server")
        guard let issuerText = about["issuer"] as? String, let issuer = Self.address(issuerText),
              let clientID = about["client_id"] as? String,
              let redirects = (about["redirect_uris"] as? [String])?.compactMap(URL.init(string:)), !redirects.isEmpty,
              redirects.allSatisfy({ $0.scheme == "http" && $0.host == "127.0.0.1" && $0.port != nil }) else {
            throw AccountError.server("That address is not a Vyuha sync server.")
        }
        let openid = try await Self.object(from: URLRequest(url: issuer.appendingPathComponent(".well-known/openid-configuration")), what: "The sign-in server")
        guard let authorization = (openid["authorization_endpoint"] as? String).flatMap(Self.address),
              let token = (openid["token_endpoint"] as? String).flatMap(Self.endpoint) else {
            throw AccountError.server("The sign-in server did not describe itself.")
        }
        let found = ServerInfo(clientID: clientID, scope: about["scope"] as? String ?? "openid", redirectURIs: redirects,
                               authorization: authorization, token: token)
        info = found
        return found
    }

    /// As `address`, but a query is allowed.
    private static func endpoint(_ text: String) -> URL? {
        guard let url = URL(string: text), let host = url.host else { return nil }
        let local = host == "localhost" || host == "127.0.0.1"
        return url.scheme == "https" || (url.scheme == "http" && local) ? url : nil
    }

    private func grant(_ info: ServerInfo, _ form: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: info.token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        let (data, response) = try await Self.send(request, what: "The sign-in server")
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard response.statusCode == 200, let access = body["access_token"] as? String else {
            let detail = body["error_description"] as? String ?? body["error"] as? String ?? "status \(response.statusCode)"
            // 4xx is the server's answer; anything else is trouble reaching it.
            throw (400..<500).contains(response.statusCode) ? AccountError.signIn(detail) : AccountError.server("The sign-in server failed: \(detail)")
        }
        let lifetime = (body["expires_in"] as? NSNumber)?.doubleValue ?? 60
        return Tokens(access: access, refresh: body["refresh_token"] as? String, expires: Date().addingTimeInterval(lifetime),
                      name: (body["id_token"] as? String).flatMap(Self.name))
    }

    static func send(_ request: URLRequest, what: String) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AccountError.server("\(what) gave no answer.") }
            return (data, http)
        } catch let error as AccountError {
            throw error
        } catch {
            throw AccountError.server("\(what) could not be reached: \(error.localizedDescription)")
        }
    }

    private static func object(from request: URLRequest, what: String) async throws -> [String: Any] {
        let (data, response) = try await send(request, what: what)
        guard response.statusCode == 200, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AccountError.server("\(what) answered with status \(response.statusCode).")
        }
        return object
    }

    /// The name inside an ID token, for display. The token came straight
    /// from the sign-in server over TLS, so its signature is not checked.
    private static func name(_ idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URL: String(parts[1])),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return claims["name"] as? String ?? claims["preferred_username"] as? String ?? claims["email"] as? String
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        self.init(base64Encoded: padded)
    }
}

/// Waits on a port of this computer for the browser to come back from
/// signing in. It listens on 127.0.0.1 only, answers one request to the
/// redirect path, and is stopped as soon as it has. Its state is touched only
/// on its own queue.
final class LoopbackReceiver: @unchecked Sendable {
    let redirectURI: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "systems.ak.vyuha.loopback")
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?
    private var started = false

    private init(redirectURI: URL, listener: NWListener) {
        self.redirectURI = redirectURI
        self.listener = listener
    }

    /// Listens on the first of the allowed addresses whose port is free.
    static func listening(on candidates: [URL]) async throws -> LoopbackReceiver {
        for candidate in candidates {
            guard let number = candidate.port, let port = NWEndpoint.Port(rawValue: UInt16(number)) else { continue }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            parameters.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: parameters) else { continue }
            let receiver = LoopbackReceiver(redirectURI: candidate, listener: listener)
            if await receiver.start() { return receiver }
        }
        throw AccountError.signIn("no port on this computer was free to receive the reply")
    }

    private func start() async -> Bool {
        await withCheckedContinuation { (ready: CheckedContinuation<Bool, Never>) in
            listener.stateUpdateHandler = { [self] state in
                guard !started else { return }
                switch state {
                case .ready:
                    started = true
                    ready.resume(returning: true)
                case .failed, .cancelled:
                    started = true
                    listener.cancel()
                    ready.resume(returning: false)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    /// The query of the request the browser makes to the redirect address.
    func callback(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result { return continuation.resume(with: result) }
                self.waiting = continuation
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                self.finish(.failure(AccountError.signIn("nothing came back from the browser in time")))
            }
        }
    }

    func stop() {
        listener.cancel()
        queue.async { self.finish(.failure(AccountError.signIn("cancelled"))) }
    }

    /// On `queue`. Only the first result counts.
    private func finish(_ outcome: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = outcome
        waiting?.resume(with: outcome)
        waiting = nil
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return connection.cancel() }
            // "GET /callback?code=…&state=… HTTP/1.1"
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            let target = parts.count >= 2 && parts[0] == "GET" ? URLComponents(string: "http://127.0.0.1" + parts[1]) : nil
            guard let target, target.path == self.redirectURI.path else {
                return self.reply(connection, status: "404 Not Found", text: "Not found.")
            }
            var query: [String: String] = [:]
            for item in target.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let failed = query["error"] != nil || query["code"] == nil
            self.reply(connection, status: "200 OK",
                       text: failed ? "Vyuha could not sign you in. You can close this window." : "Signed in to Vyuha. You can close this window.")
            self.finish(.success(query))
        }
    }

    private func reply(_ connection: NWConnection, status: String, text: String) {
        let body = "<!doctype html><meta charset=\"utf-8\"><title>Vyuha</title><body style=\"font: 16px -apple-system, sans-serif; margin: 3em\">\(text)</body>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
