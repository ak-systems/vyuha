import AppKit
import VyuhaCore

/// Watches the mouse through an event tap, recognises a window being dragged
/// by its title bar, and snaps it to the zone it is dropped on, in the layout
/// of the display it is dropped on.
final class DragMonitor {
    private enum State {
        case idle
        /// Button down, not yet moved far enough to look at anything.
        case armed(start: CGPoint)
        /// Moved: watching the window under the cursor to see whether it follows.
        case watching(window: AXUIElement, frame: CGRect, since: CFAbsoluteTime, lastCheck: CFAbsoluteTime)
        case dragging(window: AXUIElement)
        /// Not a window move, or cancelled with Esc: nothing until the button is released.
        case ignored
    }

    private static let escape: Int64 = 53
    private static let dragThreshold: CGFloat = 6
    private static let checkInterval: CFAbsoluteTime = 0.03
    /// A window being moved follows the cursor at once. A drag that has not
    /// moved its window in this long is something else (a selection, a slider).
    private static let watchLimit: CFAbsoluteTime = 0.4

    var enabled = true
    private let store: LayoutStore
    private let overlay = Overlay()
    private var state = State.idle
    private var tap: CFMachPort?

    init(store: LayoutStore) {
        self.store = store
    }

    /// Fails (returns false) until the app has the Accessibility permission.
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let monitor = Unmanaged<DragMonitor>.fromOpaque(refcon!).takeUnretainedValue()
            return monitor.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Returns true to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system switches a slow tap off; without this the app goes deaf.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            reset()
        case .leftMouseDown:
            reset()
            if enabled { state = .armed(start: event.location) }
        case .leftMouseDragged:
            dragged(to: event.location)
        case .leftMouseUp:
            if case .dragging(let window) = state { drop(window, at: event.location) }
            reset()
        case .keyDown:
            if case .dragging = state, event.getIntegerValueField(.keyboardEventKeycode) == Self.escape {
                overlay.hide()
                state = .ignored
                return true
            }
        default:
            break
        }
        return false
    }

    private func dragged(to location: CGPoint) {
        switch state {
        case .armed(let start):
            guard hypot(location.x - start.x, location.y - start.y) >= Self.dragThreshold else { return }
            guard let window = AX.window(at: location), AX.pid(of: window) != getpid(),
                  let frame = AX.frame(of: window) else {
                state = .ignored
                return
            }
            let now = CFAbsoluteTimeGetCurrent()
            state = .watching(window: window, frame: frame, since: now, lastCheck: now)

        case .watching(let window, let frame, let since, let lastCheck):
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastCheck >= Self.checkInterval else { return }
            guard let current = AX.frame(of: window) else {
                state = .ignored
                return
            }
            if current.size != frame.size {
                state = .ignored // being resized by an edge
            } else if current.origin != frame.origin {
                state = .dragging(window: window)
                update(at: location)
            } else if now - since > Self.watchLimit {
                state = .ignored
            } else {
                state = .watching(window: window, frame: frame, since: since, lastCheck: now)
            }

        case .dragging:
            update(at: location)

        case .idle, .ignored:
            break
        }
    }

    private func update(at location: CGPoint) {
        guard let target = target(at: location) else {
            overlay.hide()
            return
        }
        overlay.show(on: target.area, layout: target.layout, highlighted: target.index)
    }

    private func drop(_ window: AXUIElement, at location: CGPoint) {
        guard let target = target(at: location), let index = target.index else { return }
        let zone = target.layout.zones[index]
        let frame = flipY(target.layout.frame(of: zone, in: target.area), primaryHeight: target.primaryHeight)
        // After the mouse-up has reached the app, so its own drag has ended.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            AX.setFrame(frame, of: window)
        }
    }

    /// The usable area of the screen under the cursor, that display's layout, and
    /// the zone whose drop target the cursor is on. `location` is in Quartz
    /// coordinates.
    private func target(at location: CGPoint) -> (area: CGRect, layout: Layout, index: Int?, primaryHeight: CGFloat)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let height = primary.frame.height
        let point = flipY(location, primaryHeight: height)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return nil }
        let area = screen.visibleFrame
        // Zones held to a shape take their size from this screen's own shape.
        // A display given no layout has no zones: windows move freely on it.
        guard let assigned = store.layout(forDisplay: Display.key(of: screen)) else { return nil }
        let layout = assigned.fitted(toAspect: Double(area.width / max(area.height, 1)))
        return (area, layout, layout.zoneIndex(at: point, in: area), height)
    }

    private func reset() {
        overlay.hide()
        state = .idle
    }
}
