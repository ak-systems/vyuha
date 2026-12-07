import AppKit
import VyuhaCore

/// A click-through window over one screen's usable area, showing the drop
/// targets and the cell the window would fill.
final class Overlay {
    private let window: NSWindow
    private let view = GridView()

    init() {
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.contentView = view
    }

    func show(on area: CGRect, layout: Layout, highlighted: Int?) {
        if window.frame != area { window.setFrame(area, display: false) }
        if view.layout != layout || view.highlighted != highlighted {
            view.layout = layout
            view.highlighted = highlighted
            view.needsDisplay = true
        }
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        if window.isVisible { window.orderOut(nil) }
    }
}

private final class GridView: NSView {
    var layout = Layout(name: "", columns: 3, rows: 2)
    var highlighted: Int?

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor

        if let index = highlighted, layout.zones.indices.contains(index) {
            let frame = layout.frame(of: layout.zones[index], in: bounds)
            let cell = NSBezierPath(roundedRect: frame.insetBy(dx: 4, dy: 4), xRadius: 14, yRadius: 14)
            accent.withAlphaComponent(0.22).setFill()
            cell.fill()
            accent.withAlphaComponent(0.9).setStroke()
            cell.lineWidth = 3
            cell.stroke()
        }

        for (index, zone) in layout.zones.enumerated() where index != highlighted {
            let pad = NSBezierPath(roundedRect: layout.pad(of: zone, in: bounds), xRadius: 14, yRadius: 14)
            NSColor.black.withAlphaComponent(0.12).setFill()
            pad.fill()
            NSColor.white.withAlphaComponent(0.55).setStroke()
            pad.lineWidth = 2
            pad.setLineDash([10, 8], count: 2, phase: 0)
            pad.stroke()
        }
    }
}
