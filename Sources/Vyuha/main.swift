import AppKit
import ServiceManagement
import VyuhaCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = LayoutStore()
    private lazy var monitor = DragMonitor(store: store)
    private let editor = LayoutEditorWindow()
    private var statusItem: NSStatusItem!
    private var needsPermission = true
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.grid.3x2", accessibilityDescription: "Vyuha")

        let menu = NSMenu()
        menu.delegate = self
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
            needsPermission = false
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        needsPermission = true
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.startWhenTrusted()
            }
        }
    }

    @objc private func toggleEnabled() {
        monitor.enabled.toggle()
    }

    /// A layout to use on a display.
    private final class Choice: NSObject {
        let layout: UUID
        let display: String

        init(layout: UUID, display: String) {
            self.layout = layout
            self.display = display
        }
    }

    @objc private func chooseLayout(_ sender: NSMenuItem) {
        if let choice = sender.representedObject as? Choice { store.assign(choice.layout, toDisplay: choice.display) }
    }

    /// The saved layouts, with a tick on the one the display uses.
    private func addLayouts(for display: Display, to menu: NSMenu) {
        let current = store.layout(forDisplay: display.id).id
        for layout in store.library.layouts {
            let item = menu.addItem(withTitle: layout.name, action: #selector(chooseLayout(_:)), keyEquivalent: "")
            item.target = self
            item.state = layout.id == current ? .on : .off
            item.representedObject = Choice(layout: layout.id, display: display.id)
        }
    }

    @objc private func editLayouts() {
        editor.show(store: store)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.save() // a change made in the last moment is still pending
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
    /// Built each time the menu opens: the layouts change in the editor,
    /// displays come and go, and the login item can be switched off in System
    /// Settings.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        func add(_ title: String, _ action: Selector, on: Bool = false) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            return item
        }

        if needsPermission {
            _ = add("Grant Accessibility Access…", #selector(openAccessibilitySettings))
            menu.addItem(.separator())
        }
        let displays = Display.all()
        if displays.count == 1 {
            addLayouts(for: displays[0], to: menu)
        } else {
            // Each display has its own layout: one submenu apiece.
            for display in displays {
                let item = menu.addItem(withTitle: "\(display.name): \(store.layout(forDisplay: display.id).name)",
                                        action: nil, keyEquivalent: "")
                item.submenu = NSMenu()
                addLayouts(for: display, to: item.submenu!)
            }
        }
        _ = add("Edit Layouts…", #selector(editLayouts))
        menu.addItem(.separator())
        _ = add("Enabled", #selector(toggleEnabled), on: monitor.enabled)
        _ = add("Launch at Login", #selector(toggleLaunchAtLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Vyuha", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
