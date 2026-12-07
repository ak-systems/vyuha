import AppKit
import VyuhaCore

/// One connected screen, as the layouts see it.
struct Display: Identifiable, Hashable {
    /// Stable for a monitor across restarts and re-plugging; what a layout is
    /// assigned to.
    let id: String
    let name: String
    /// The whole screen in points.
    let frame: CGSize
    /// The area windows may use, in points: the screen less menu bar and Dock.
    let usable: CGSize
    /// Pixels per point: 1 on a standard display, 2 on Retina.
    let scale: CGFloat

    /// The resolution as the monitor reports it, e.g. "6144 × 2560".
    var resolution: String {
        "\(Int((frame.width * scale).rounded())) × \(Int((frame.height * scale).rounded()))"
    }

    var metrics: ScreenMetrics { ScreenMetrics(size: usable, scale: scale) }

    init(id: String, name: String, frame: CGSize, usable: CGSize, scale: CGFloat) {
        self.id = id
        self.name = name
        self.frame = frame
        self.usable = usable
        self.scale = scale
    }

    init(_ screen: NSScreen) {
        self.init(id: Self.key(of: screen), name: screen.localizedName, frame: screen.frame.size,
                  usable: screen.visibleFrame.size, scale: screen.backingScaleFactor)
        Self.models[id] = "model:\(name)@\(resolution.replacingOccurrences(of: " × ", with: "x"))"
    }

    /// For each monitor seen, a name for its make and resolution. A monitor
    /// with no layout of its own takes the one chosen for another of its
    /// kind, such as the same model on another computer.
    private(set) static var models: [String: String] = [:]

    static func all() -> [Display] { NSScreen.screens.map(Display.init) }

    /// A monitor from the history, as a display to arrange. With the monitor
    /// unplugged the menu bar and Dock are unknown: the whole screen stands
    /// for the usable area.
    init(_ monitor: Monitor) {
        let size = CGSize(width: monitor.width, height: monitor.height)
        self.init(id: monitor.id, name: monitor.name, frame: size, usable: size, scale: CGFloat(monitor.scale))
    }

    /// The display the user is looking at: the one with the key window.
    static var current: Display? { (NSScreen.main ?? NSScreen.screens.first).map(Display.init) }

    private static var keys: [CGDirectDisplayID: String] = [:]

    /// Main thread only. The system's UUID for the monitor; its numeric id
    /// changes with the port it is plugged into.
    static func key(of screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let id = number.map { CGDirectDisplayID($0.uint32Value) } ?? 0
        if let known = keys[id] { return known }
        let key: String
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            key = CFUUIDCreateString(nil, uuid) as String
        } else {
            key = "display-\(id)"
        }
        keys[id] = key
        _ = Display(screen) // records its model
        return key
    }
}
