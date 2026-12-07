import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = DragMonitor()
    private var statusItem: NSStatusItem!
    private var enabledItem: NSMenuItem!
    private var permissionItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.grid.3x2", accessibilityDescription: "Vyuha")

        let menu = NSMenu()
        permissionItem = menu.addItem(withTitle: "Grant Accessibility Access…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        enabledItem = menu.addItem(withTitle: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.state = .on
        loginItem = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Vyuha", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        // Shows the system prompt once; the tap cannot be created before the grant.
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        startWhenTrusted()
        watchForReplacement()
    }

    /// An upgrade swaps the bundle under the running app, and Homebrew cannot
    /// reopen it (its install steps are sandboxed). So the app follows its own
    /// executable: replaced means start the new copy, gone means quit.
    private func watchForReplacement() {
        guard let executable = Bundle.main.executableURL else { return }
        let launched = Self.identity(of: executable)
        var pending: FileIdentity?
        var missing = 0
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            guard let current = Self.identity(of: executable) else {
                // Mid-upgrade the bundle is briefly absent: only a lasting absence is an uninstall.
                missing += 1
                if missing >= 6 { NSApp.terminate(nil) }
                return
            }
            missing = 0
            guard current != launched else { return }
            // Seen unchanged twice, so the new copy is fully in place.
            guard current == pending else {
                pending = current
                return
            }
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-n", Bundle.main.bundlePath]
            try? open.run()
            NSApp.terminate(nil)
        }
    }

    private struct FileIdentity: Equatable {
        let inode: UInt64
        let modified: Date
    }

    private static func identity(of url: URL) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let inode = attributes[.systemFileNumber] as? UInt64,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return FileIdentity(inode: inode, modified: modified)
    }

    private func startWhenTrusted() {
        if AXIsProcessTrusted(), monitor.start() {
            permissionItem.isHidden = true
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        permissionItem.isHidden = false
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.startWhenTrusted()
            }
        }
    }

    @objc private func toggleEnabled() {
        monitor.enabled.toggle()
        enabledItem.state = monitor.enabled ? .on : .off
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

extension AppDelegate: NSMenuDelegate {
    /// Read each time the menu opens: the login item can also be switched off
    /// in System Settings → General → Login Items.
    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
