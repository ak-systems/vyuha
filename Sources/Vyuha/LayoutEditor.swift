import AppKit
import SwiftUI
import VyuhaCore

/// SwiftUI has a `Layout` and an `Axis` of its own; in this app the words
/// mean ours.
typealias Layout = VyuhaCore.Layout
typealias Axis = VyuhaCore.Axis

/// The screen the editor's drawing stands for.
struct ScreenMetrics {
    /// The usable area in points (what windows are sized in).
    var size: CGSize
    /// Pixels per point: 1 on a standard display, 2 on Retina.
    var scale: CGFloat

    var aspect: CGFloat { size.width / max(size.height, 1) }
}

/// The Layouts window: the saved layouts on the left, and on the right the
/// selected one's settings above a scale drawing of the screen to arrange.
struct LayoutEditorView: View {
    @ObservedObject var store: LayoutStore
    let screen: ScreenMetrics
    @State private var selection: UUID?
    /// The zone whose constraints are shown under the drawing.
    @State private var zone: Zone?

    init(store: LayoutStore, screen: ScreenMetrics, initialSelection: UUID? = nil, initialZone: Zone? = nil) {
        self.store = store
        self.screen = screen
        _selection = State(initialValue: initialSelection ?? store.library.activeID)
        _zone = State(initialValue: initialZone)
    }

    private var selected: Layout? {
        store.library.layouts.first { $0.id == selection }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 200)
            Divider()
            if let layout = selected {
                detail(layout)
            } else {
                Text("Select a layout").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, minHeight: 520)
        .onChange(of: selection) { _ in zone = nil }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(store.library.layouts) { layout in
                    HStack(spacing: 8) {
                        LayoutThumbnail(layout: layout).frame(width: 34, height: 20)
                        Text(layout.name).lineLimit(1)
                        Spacer()
                        if layout.id == store.library.activeID {
                            Image(systemName: "checkmark").foregroundColor(.accentColor)
                                .help("In use")
                        }
                    }
                    .tag(layout.id as UUID?)
                }
            }
            Divider()
            HStack(spacing: 2) {
                Button { selection = store.add(copying: nil) } label: { Image(systemName: "plus") }
                    .help("New layout")
                Button { selection = store.add(copying: selected) } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicate this layout")
                    .disabled(selected == nil)
                Button { if let id = selection { selection = store.remove(id) } } label: { Image(systemName: "minus") }
                    .help("Delete this layout")
                    .disabled(selected == nil || store.library.layouts.count < 2)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func detail(_ layout: Layout) -> some View {
        let id = layout.id
        func edit(_ change: (inout Layout) -> Void) { store.update(id, change) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Name", text: Binding(get: { layout.name }, set: { name in edit { $0.name = name } }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                if layout.id == store.library.activeID {
                    Label("In use", systemImage: "checkmark.circle.fill").foregroundColor(.secondary)
                } else {
                    Button("Use This Layout") { store.activate(id) }
                }
            }

            HStack(spacing: 18) {
                Stepper("Columns: \(layout.columns.count)",
                        value: Binding(get: { layout.columns.count }, set: { n in edit { $0.setColumnCount(n) } }),
                        in: 1...Layout.maxColumns)
                Stepper("Rows: \(layout.rows.count)",
                        value: Binding(get: { layout.rows.count }, set: { n in edit { $0.setRowCount(n) } }),
                        in: 1...Layout.maxRows)
                Spacer()
                Button("Equal Sizes") { edit { $0.equalise() } }
            }

            HStack(spacing: 18) {
                Toggle("Mirror left and right",
                       isOn: Binding(get: { layout.mirrorColumns }, set: { on in edit { $0.setMirrorColumns(on) } }))
                    .help("Keep matching columns on the left and right the same width")
                Toggle("Mirror top and bottom",
                       isOn: Binding(get: { layout.mirrorRows }, set: { on in edit { $0.setMirrorRows(on) } }))
                    .help("Keep matching rows at the top and bottom the same height")
                Spacer()
            }

            LayoutCanvas(layout: layout, screen: screen, selected: $zone, edit: { store.update(id, $0) })
                .aspectRatio(screen.aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            constraintBar(layout)

            Text("Drag a line to resize. Drag from one zone to another to merge them. Double-click a merged zone to split it.")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .padding(20)
    }

    /// For the clicked zone: which other zone, if any, it must match in width
    /// and in height.
    @ViewBuilder
    private func constraintBar(_ layout: Layout) -> some View {
        if let zone, let index = layout.zones.firstIndex(of: zone) {
            HStack(spacing: 16) {
                Text("Zone \(index + 1)").fontWeight(.semibold)
                constraintPicker("Width", layout: layout, zone: zone, axis: .width)
                constraintPicker("Height", layout: layout, zone: zone, axis: .height)
                Spacer()
            }
        } else {
            Text("Click a zone to keep its width or height the same as another zone's.")
                .font(.callout)
                .foregroundColor(.secondary)
        }
    }

    private func constraintPicker(_ title: String, layout: Layout, zone: Zone, axis: Axis) -> some View {
        let current = layout.target(of: zone, axis: axis)
        var options = layout.candidates(for: zone, axis: axis)
        if let current, !options.contains(current) { options.append(current) }
        let id = layout.id
        let choice = Binding<Zone?>(
            get: { current },
            set: { other in store.update(id) { $0.setSameSize(zone, as: other, axis: axis) } }
        )
        return Picker(title, selection: choice) {
            Text("Free").tag(Zone?.none)
            ForEach(options, id: \.self) { other in
                Text("Same as zone \((layout.zones.firstIndex(of: other) ?? 0) + 1)").tag(Zone?.some(other))
            }
        }
        .frame(width: 230)
        .disabled(options.isEmpty)
        .help(options.isEmpty ? "No other zone it could match" : "Keep this zone's \(title.lowercased()) equal to another zone's")
    }
}

/// A scale drawing of the screen: zones to select, merge and split, and the
/// lines between them to drag.
struct LayoutCanvas: View {
    let layout: Layout
    let screen: ScreenMetrics
    @Binding var selected: Zone?
    let edit: ((inout Layout) -> Void) -> Void
    /// While dragging across zones: the layout as it would be after the merge.
    @State private var merged: Layout?

    private static let space = "canvas"
    private let gap: CGFloat = 6

    private struct Handle: Hashable {
        let vertical: Bool
        /// The divider's index, as moveColumnDivider and moveRowDivider take it.
        let divider: Int
        /// The track across the divider that this piece of it runs along.
        let track: Int
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))

                ForEach(Array(layout.zones.enumerated()), id: \.element) { index, zone in
                    zoneView(index: index, zone: zone, size: size)
                }

                if let merged, let zone = merged.zones.first(where: { !layout.zones.contains($0) }) {
                    let rect = scaled(merged.unitRect(of: zone), size).insetBy(dx: gap / 2, dy: gap / 2)
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18)))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }

                ForEach(handles, id: \.self) { handle in
                    handleView(handle, size: size)
                }
            }
            .coordinateSpace(name: Self.space)
        }
    }

    private func zoneView(index: Int, zone: Zone, size: CGSize) -> some View {
        let unit = layout.unitRect(of: zone)
        let rect = scaled(unit, size).insetBy(dx: gap / 2, dy: gap / 2)
        let isSelected = selected == zone
        return RoundedRectangle(cornerRadius: 8)
            .fill(Color.accentColor.opacity(isSelected ? 0.4 : 0.22))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor.opacity(isSelected ? 1 : 0.7), lineWidth: isSelected ? 3 : 1.5))
            .overlay(label(index: index, zone: zone, unit: unit).padding(4))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
            .onTapGesture(count: 2) { edit { $0.split(zone) } }
            .onTapGesture { selected = isSelected ? nil : zone }
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
                    .onChanged { drag in
                        var copy = layout
                        copy.merge(from: cell(at: drag.startLocation, size), to: cell(at: drag.location, size))
                        merged = copy == layout ? nil : copy
                    }
                    .onEnded { drag in
                        merged = nil
                        let from = cell(at: drag.startLocation, size), to = cell(at: drag.location, size)
                        edit { $0.merge(from: from, to: to) }
                    }
            )
    }

    /// The zone's number, its share of the screen, its size in pixels, and
    /// the zones it is held equal to.
    private func label(index: Int, zone: Zone, unit: CGRect) -> some View {
        let frame = layout.frame(of: zone, in: CGRect(origin: .zero, size: screen.size))
        let pixels = "\(Int((frame.width * screen.scale).rounded())) × \(Int((frame.height * screen.scale).rounded())) px"
        let links = [linkText("↔", zone, .width), linkText("↕", zone, .height)].compactMap { $0 }
        return VStack(spacing: 2) {
            Text("\(index + 1)").font(.title2.weight(.semibold))
            Text("\(percent(unit.width)) × \(percent(unit.height))").font(.caption)
            Text(pixels).font(.caption).foregroundColor(.secondary)
            if !links.isEmpty {
                Text(links.joined(separator: "   ")).font(.caption.weight(.medium)).foregroundColor(.accentColor)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private func linkText(_ symbol: String, _ zone: Zone, _ axis: Axis) -> String? {
        let numbers = layout.linked(to: zone, axis: axis).compactMap { layout.zones.firstIndex(of: $0) }.map { String($0 + 1) }
        return numbers.isEmpty ? nil : "\(symbol) = \(numbers.joined(separator: ", "))"
    }

    private func handleView(_ handle: Handle, size: CGSize) -> some View {
        let xs: [CGFloat] = layout.columnEdges.map { CGFloat($0) * size.width }
        let ys: [CGFloat] = layout.rowEdges.map { CGFloat($0) * size.height }
        let rect: CGRect
        let mark: CGSize
        if handle.vertical {
            let top = ys[handle.track], bottom = ys[handle.track + 1]
            rect = CGRect(x: xs[handle.divider + 1] - 7, y: top, width: 14, height: bottom - top)
            mark = CGSize(width: 4, height: min(36, rect.height * 0.4))
        } else {
            let left = xs[handle.track], right = xs[handle.track + 1]
            rect = CGRect(x: left, y: ys[handle.divider + 1] - 7, width: right - left, height: 14)
            mark = CGSize(width: min(36, rect.width * 0.4), height: 4)
        }

        return Capsule()
            .fill(Color.primary.opacity(0.45))
            .frame(width: mark.width, height: mark.height)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .modifier(ResizeCursor(vertical: handle.vertical))
            .position(x: rect.midX, y: rect.midY)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .onChanged { drag in
                        if handle.vertical {
                            edit { $0.moveColumnDivider(handle.divider, to: Double(drag.location.x / size.width)) }
                        } else {
                            edit { $0.moveRowDivider(handle.divider, to: Double(drag.location.y / size.height)) }
                        }
                    }
            )
    }

    /// A draggable piece for every stretch of a track boundary that separates
    /// two zones. Where a merged zone lies across the boundary there is none,
    /// so a drag there starts a merge instead.
    private var handles: [Handle] {
        var result: [Handle] = []
        for divider in 0..<(layout.columns.count - 1) {
            for row in 0..<layout.rows.count
            where layout.zoneIndex(column: divider, row: row) != layout.zoneIndex(column: divider + 1, row: row) {
                result.append(Handle(vertical: true, divider: divider, track: row))
            }
        }
        for divider in 0..<(layout.rows.count - 1) {
            for column in 0..<layout.columns.count
            where layout.zoneIndex(column: column, row: divider) != layout.zoneIndex(column: column, row: divider + 1) {
                result.append(Handle(vertical: false, divider: divider, track: column))
            }
        }
        return result
    }

    private func scaled(_ unit: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: unit.minX * size.width, y: unit.minY * size.height, width: unit.width * size.width, height: unit.height * size.height)
    }

    private func cell(at point: CGPoint, _ size: CGSize) -> (column: Int, row: Int) {
        layout.cell(atUnit: CGPoint(x: point.x / max(size.width, 1), y: point.y / max(size.height, 1)))
    }

    private func percent(_ fraction: CGFloat) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}

/// Shows a resize cursor over the view and nowhere else. The system owns the
/// cursor here: pushing and popping NSCursor from hover callbacks loses count
/// when a view is replaced mid-drag, and leaves the resize cursor stuck.
private struct ResizeCursor: ViewModifier {
    /// A vertical line, dragged left and right.
    let vertical: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(vertical ? .columnResize : .rowResize)
        } else {
            content.background(CursorRect(cursor: vertical ? .resizeLeftRight : .resizeUpDown))
        }
    }
}

/// Before macOS 15: an AppKit cursor rectangle the size of the view.
private struct CursorRect: NSViewRepresentable {
    let cursor: NSCursor

    func makeNSView(context: Context) -> CursorView { CursorView(cursor: cursor) }

    func updateNSView(_ view: CursorView, context: Context) {
        view.cursor = cursor
        view.window?.invalidateCursorRects(for: view)
    }

    final class CursorView: NSView {
        var cursor: NSCursor

        init(cursor: NSCursor) {
            self.cursor = cursor
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

        // Clicks and drags belong to the SwiftUI view above.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A small picture of a layout for the list.
struct LayoutThumbnail: View {
    let layout: Layout

    var body: some View {
        GeometryReader { geometry in
            ForEach(layout.zones, id: \.self) { zone in
                let unit = layout.unitRect(of: zone)
                let rect = CGRect(x: unit.minX * geometry.size.width, y: unit.minY * geometry.size.height,
                                  width: unit.width * geometry.size.width, height: unit.height * geometry.size.height)
                    .insetBy(dx: 0.75, dy: 0.75)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.55))
                    .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }
}

/// Owns the one Layouts window.
final class LayoutEditorWindow {
    private var window: NSWindow?

    func show(store: LayoutStore) {
        if window == nil {
            // Sizes are shown for the main display; the layout itself is
            // proportional and applies to every display.
            let display = NSScreen.main ?? NSScreen.screens[0]
            let screen = ScreenMetrics(size: display.visibleFrame.size, scale: display.backingScaleFactor)
            let created = NSWindow(contentViewController: NSHostingController(rootView: LayoutEditorView(store: store, screen: screen)))
            created.title = "Vyuha Layouts"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.isReleasedWhenClosed = false
            created.setContentSize(NSSize(width: 1000, height: 620))
            created.center()
            window = created
        }
        // A menu-bar app is never frontmost by itself.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
