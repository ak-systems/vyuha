import Foundation
import VyuhaCore

/// Finds out whether a later release exists, and installs it through
/// Homebrew, which is how the app is distributed. Main thread only;
/// callbacks arrive on the main thread.
final class Updater {
    enum Check {
        case current
        /// A later version, and its release page.
        case available(version: String, page: URL)
        case failed(String)
    }

    static let releasePage = URL(string: "https://github.com/ak-systems/vyuha/releases/latest")!
    private static let latest = URL(string: "https://api.github.com/repos/ak-systems/vyuha/releases/latest")!

    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    /// The later version the last check found, if any.
    private(set) var available: String?
    private(set) var isChecking = false
    /// While Homebrew is replacing the app. The app must outlive that: it
    /// restarts into the new copy only afterwards.
    private(set) var isInstalling = false

    func check(_ done: @escaping (Check) -> Void) {
        guard !isChecking else { return }
        isChecking = true
        var request = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Vyuha", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let result = Self.read(data, response, error, running: self.version)
            DispatchQueue.main.async {
                self.isChecking = false
                if case .available(let version, _) = result { self.available = version }
                if case .current = result { self.available = nil }
                done(result)
            }
        }.resume()
    }

    private static func read(_ data: Data?, _ response: URLResponse?, _ error: Error?, running: String) -> Check {
        if let error { return .failed(error.localizedDescription) }
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200, let data,
              let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = release["tag_name"] as? String else {
            return .failed("GitHub did not say what the latest release is.")
        }
        guard isVersion(tag, newerThan: running) else { return .current }
        return .available(version: String(tag.drop { $0 == "v" }), page: releasePage)
    }

    /// Homebrew, if this copy of the app was installed by it.
    static var homebrew: URL? {
        ["/opt/homebrew", "/usr/local"].map(URL.init(fileURLWithPath:)).first { prefix in
            let files = FileManager.default
            return files.isExecutableFile(atPath: prefix.appendingPathComponent("bin/brew").path)
                && files.fileExists(atPath: prefix.appendingPathComponent("Caskroom/vyuha").path)
        }?.appendingPathComponent("bin/brew")
    }

    /// Runs `brew update` and `brew upgrade --cask vyuha`. `done` gets nil
    /// on success, else the end of Homebrew's output. On success the app's
    /// own bundle has been replaced, and the app restarts into it.
    func install(_ done: @escaping (String?) -> Void) {
        guard !isInstalling, let brew = Self.homebrew else { return done("Homebrew was not found.") }
        isInstalling = true
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            for arguments in [["update"], ["upgrade", "--cask", "vyuha"]] {
                let (status, output) = Self.run(brew, arguments)
                if status != 0 {
                    failure = "brew \(arguments.joined(separator: " ")) failed:\n" + output.suffix(600)
                    break
                }
            }
            DispatchQueue.main.async {
                self.isInstalling = false
                done(failure)
            }
        }
    }

    private static func run(_ tool: URL, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        // Read to the end before waiting: a full pipe would stall brew.
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}
