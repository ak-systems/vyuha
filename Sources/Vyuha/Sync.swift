import Combine
import Foundation
import VyuhaCore

/// Keeps this computer's layouts and the account's copy on the sync server
/// the same. Each sync reads the server's copy, merges it with the local one
/// against what the two last agreed on (`LayoutLibrary.merged`), and writes
/// the result wherever it differs. Without a server, signed out or out of
/// reach, the app goes on with its local copy.
@MainActor
final class SyncEngine: ObservableObject {
    enum Status: Equatable {
        case off
        case syncing
        case synced(Date)
        case failed(String)
        /// The account's copy is not something this version can read. It is
        /// left alone until the user chooses to replace it.
        case unreadable(String)
    }

    @Published private(set) var status = Status.off

    private let store: LayoutStore
    private let account: Account
    private let stateURL: URL?
    private var watching: Set<AnyCancellable> = []
    private var timer: Timer?
    private var running = false
    private var again = false

    /// What this computer and the server last agreed on, and for which
    /// server: the base of the next merge.
    private struct Agreed: Codable {
        var server: String
        var version: Int
        var library: LayoutLibrary
    }

    private enum Reply {
        case found(version: Int, document: [String: Any])
        case none
        case stale
    }

    init(store: LayoutStore, account: Account, stateURL: URL?) {
        self.store = store
        self.account = account
        self.stateURL = stateURL
    }

    /// Syncs now, after each change (once the changes pause), when the
    /// account changes, and every few minutes for changes made elsewhere.
    func start() {
        store.$library.dropFirst().removeDuplicates().debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }.store(in: &watching)
        account.$tokens.dropFirst().map { $0 != nil }.removeDuplicates()
            .sink { [weak self] signedIn in
                if signedIn { self?.sync() } else { self?.status = .off }
            }.store(in: &watching)
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
        sync()
    }

    func sync() {
        Task { await run(replacing: false) }
    }

    /// Puts this computer's layouts in place of an unreadable copy.
    func replaceRemote() {
        Task { await run(replacing: true) }
    }

    func run(replacing: Bool) async {
        guard account.isSignedIn, let server = account.server else {
            status = .off
            return
        }
        guard !running else {
            again = true
            return
        }
        running = true
        status = .syncing
        do {
            try await exchange(with: server, replacing: replacing)
            status = .synced(Date())
        } catch Unreadable.document(let why) {
            status = .unreadable(why)
        } catch AccountError.signedOut {
            status = .off
        } catch {
            status = .failed(error.localizedDescription)
        }
        running = false
        if again {
            again = false
            await run(replacing: false)
        }
    }

    private enum Unreadable: Error { case document(String) }

    private func exchange(with server: URL, replacing: Bool) async throws {
        let base = agreed(for: server)
        for _ in 0..<4 {
            switch try await send("GET", server, body: nil, condition: nil) {
            case .stale:
                continue
            case .none:
                let local = store.library
                if case .found(let version, _) = try await send("PUT", server, body: local, condition: ("If-None-Match", "*")) {
                    return remember(Agreed(server: server.absoluteString, version: version, library: local))
                }
            case .found(let version, let document):
                let local = store.library
                let merged: LayoutLibrary
                if replacing {
                    merged = local
                } else {
                    let remote = try read(document)
                    merged = LayoutLibrary.merged(base: base?.library, local: local, remote: remote)
                    if merged == remote {
                        if merged != local { store.replace(merged) }
                        return remember(Agreed(server: server.absoluteString, version: version, library: merged))
                    }
                }
                if case .found(let written, _) = try await send("PUT", server, body: merged, condition: ("If-Match", "\"\(version)\"")) {
                    if merged != store.library { store.replace(merged) }
                    return remember(Agreed(server: server.absoluteString, version: written, library: merged))
                }
                // Another computer wrote first: read again.
            }
        }
        throw AccountError.server("The layouts kept changing elsewhere; they will sync on the next try.")
    }

    private func read(_ document: [String: Any]) throws -> LayoutLibrary {
        guard (document["schema"] as? Int ?? 0) == 1 else {
            throw Unreadable.document("The layouts kept for this account were saved by a newer Vyuha. Update this one.")
        }
        guard let stored = document["library"], JSONSerialization.isValidJSONObject(stored),
              let data = try? JSONSerialization.data(withJSONObject: stored),
              let library = try? LayoutLibrary(data: data) else {
            throw Unreadable.document("The layouts kept for this account cannot be read.")
        }
        return library
    }

    /// One request to the profile. A refused token is renewed once.
    private func send(_ method: String, _ server: URL, body: LayoutLibrary?, condition: (String, String)?) async throws -> Reply {
        var request = URLRequest(url: server.appendingPathComponent("v1/profile"))
        request.httpMethod = method
        if let condition { request.setValue(condition.1, forHTTPHeaderField: condition.0) }
        if let body {
            let library = try JSONSerialization.jsonObject(with: body.encoded())
            request.httpBody = try JSONSerialization.data(withJSONObject: ["document": ["schema": 1, "library": library]])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (field, value) in Self.device { request.setValue(value, forHTTPHeaderField: field) }
        for attempt in 0..<2 {
            request.setValue("Bearer \(try await account.accessToken(fresh: attempt > 0))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await Account.send(request, what: "The sync server")
            switch response.statusCode {
            case 200:
                guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let version = reply["version"] as? Int, let document = reply["document"] as? [String: Any] else {
                    throw AccountError.server("The sync server's answer made no sense.")
                }
                return .found(version: version, document: document)
            case 404: return .none
            case 412: return .stale
            case 401: continue
            default: throw AccountError.server("The sync server answered with status \(response.statusCode).")
            }
        }
        throw AccountError.server("The sync server did not accept this sign-in.")
    }

    // MARK: This computer

    /// What tells the server which computer is syncing, so the account can
    /// show which ones have the latest layouts: an id made once for this
    /// installation, the computer's name, and the app's version.
    static let device: [(String, String)] = {
        let defaults = UserDefaults.standard
        let key = "deviceID"
        let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: key)
        let name = Host.current().localizedName ?? "Mac"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return [
            ("X-Vyuha-Device", id.uuidString.lowercased()),
            ("X-Vyuha-Device-Name", name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Mac"),
            ("X-Vyuha-App", version),
        ]
    }()

    // MARK: What was agreed

    private func agreed(for server: URL) -> Agreed? {
        guard let stateURL, let data = try? Data(contentsOf: stateURL),
              let agreed = try? JSONDecoder().decode(Agreed.self, from: data),
              agreed.server == server.absoluteString, agreed.library.layouts.allSatisfy(\.isValid) else { return nil }
        return agreed
    }

    private func remember(_ agreed: Agreed) {
        guard let stateURL, let data = try? JSONEncoder().encode(agreed) else { return }
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
    }

    /// Signing out forgets what was agreed, so the next sign-in, perhaps as
    /// someone else, starts by adding the two libraries together.
    func forget() {
        if let stateURL { try? FileManager.default.removeItem(at: stateURL) }
        status = .off
    }
}
