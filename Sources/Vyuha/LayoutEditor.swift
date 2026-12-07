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

/// The Layouts window. Along the top, the display being arranged; on the
/// left the saved layouts and suggestions for that display; on the right the
/// selected layout's settings above a scale drawing of the display.
struct LayoutEditorView: View {
    @ObservedObject var store: LayoutStore
    @State private var displays: [Display]
    @State private var displayKey: String
    @State private var selection: UUID?
    /// The zones selected in the drawing, in the order they were clicked.
    @State private var zones: [Zone]
    private let initialMenu: LayoutCanvas.Menu?

    init(store: LayoutStore, displays: [Display], initialDisplay: String? = nil, initialSelection: UUID? = nil,
         initialZones: [Zone] = [], initialMenu: LayoutCanvas.Menu? = nil) {
        self.store = store
        let key = initialDisplay ?? displays.first?.id ?? ""
        _displays = State(initialValue: displays)
        _displayKey = State(initialValue: key)
        _selection = State(initialValue: initialSelection ?? store.layout(forDisplay: key).id)
        _zones = State(initialValue: initialZones)
        self.initialMenu = initialMenu
    }

    private var selected: Layout? {
        store.library.layouts.first { $0.id == selection }
    }

    /// The display being arranged.
    private var display: Display {
        displays.first { $0.id == displayKey } ?? displays.first
            ?? Display(id: "", name: "Display", frame: CGSize(width: 1920, height: 1080),
                       usable: CGSize(width: 1920, height: 1055), scale: 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            displayBar
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 220)
                Divider()
                if let layout = selected {
                    detail(layout)
                } else {
                    Text("Select a layout").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 880, minHeight: 580)
        .onChange(of: selection) { _ in zones = [] }
        .onChange(of: displayKey) { key in selection = store.layout(forDisplay: key).id }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = Display.all()
            if !displays.contains(where: { $0.id == displayKey }) { displayKey = displays.first?.id ?? "" }
        }
    }

    /// Which display is being arranged, and what it uses now.
    private var displayBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "display").foregroundColor(.secondary)
            if displays.count > 1 {
                Picker("Display", selection: $displayKey) {
                    ForEach(displays) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } else {
                Text(display.name).fontWeight(.medium)
            }
            Text(display.resolution).foregroundColor(.secondary)
            Spacer()
            Text("Uses \(store.layout(forDisplay: display.id).name)").foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func users(of layout: Layout) -> [Display] {
        displays.filter { store.layout(forDisplay: $0.id).id == layout.id }
    }

    /// Layouts that suit this display's shape and are not saved already.
    private var suggestions: [Layout] {
        Layout.recommended(width: Double(display.frame.width), height: Double(display.frame.height)).filter { suggestion in
            !store.library.layouts.contains { $0.sameArrangement(as: suggestion) }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section("Layouts") {
                    ForEach(store.library.layouts) { layout in
                        HStack(spacing: 8) {
                            LayoutThumbnail(layout: layout).frame(width: 34, height: 20)
                            Text(layout.name).lineLimit(1)
                            Spacer()
                            useMark(layout)
                        }
                        .tag(layout.id as UUID?)
                    }
                }
                if !suggestions.isEmpty {
                    Section("Suggested for this display") {
                        ForEach(suggestions, id: \.name) { suggestion in
                            HStack(spacing: 8) {
                                LayoutThumbnail(layout: suggestion).frame(width: 34, height: 20)
                                Text(suggestion.name).lineLimit(1).foregroundColor(.secondary)
                                Spacer()
                                Button { selection = store.add(suggestion) } label: { Image(systemName: "plus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Add to my layouts")
                            }
                        }
                    }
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

    /// A tick on the layout this display uses; a fainter mark on one that
    /// only other displays use.
    @ViewBuilder
    private func useMark(_ layout: Layout) -> some View {
        let users = users(of: layout)
        if users.contains(where: { $0.id == display.id }) {
            Image(systemName: "checkmark").foregroundColor(.accentColor).help("In use on \(display.name)")
        } else if !users.isEmpty {
            Image(systemName: "display").foregroundColor(.secondary)
                .help("In use on \(users.map(\.name).joined(separator: ", "))")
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
                if store.layout(forDisplay: display.id).id == id {
                    Label("In use on \(display.name)", systemImage: "checkmark.circle.fill").foregroundColor(.secondary)
                } else {
                    Button("Use on \(display.name)") { store.assign(id, toDisplay: display.id) }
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
            }

            LayoutCanvas(layout: layout, screen: display.metrics, selected: $zones, edit: { store.update(id, $0) },
                         initialMenu: initialMenu)
                .aspectRatio(display.metrics.aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            constraintBar(layout)

            Text("Drag a line to resize. Drag from one zone to another to merge them. Right-click a zone to split it or match sizes.")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .padding(20)
    }

    /// For the selected zones: hold them to the same width or height, or let
    /// them go.
    @ViewBuilder
    private func constraintBar(_ layout: Layout) -> some View {
        let group = zones.filter(layout.zones.contains)
        let id = layout.id
        if group.isEmpty {
            Text("Click a zone to select it and Shift-click to select more, then keep them the same width or height.")
                .font(.callout)
                .foregroundColor(.secondary)
        } else {
            let numbers = group.compactMap { layout.zones.firstIndex(of: $0) }.map { String($0 + 1) }.joined(separator: ", ")
            HStack(spacing: 12) {
                Text(group.count == 1 ? "Zone \(numbers)" : "Zones \(numbers)").fontWeight(.semibold)
                Button("Same Width") { store.update(id) { $0.setSameSize(group, axis: .width) } }
                    .disabled(!layout.canSetSameSize(group, axis: .width))
                Button("Same Height") { store.update(id) { $0.setSameSize(group, axis: .height) } }
                    .disabled(!layout.canSetSameSize(group, axis: .height))
                Button("Remove Constraints") {
                    store.update(id) {
                        $0.free(group, axis: .width)
                        $0.free(group, axis: .height)
                    }
                }
                .disabled(!LayoutCanvas.isHeld(group, in: layout))
                Spacer()
                if group.count == 1 { Text("Shift-click another zone to match it.").font(.callout).foregroundColor(.secondary) }
            }
        }
    }
}

/// A scale drawing of the screen: zones to select, merge and split, and the
/// lines between them to drag.
struct LayoutCanvas: View {
    let layout: Layout
    let screen: ScreenMetrics
    @Binding var selected: [Zone]
    let edit: ((inout Layout) -> Void) -> Void
    /// While dragging across zones: the layout as it would be after the merge.
    @State private var merged: Layout?
    /// The split menu, while it is open.
    @State private var menu: Menu?

    /// The menu a right-click opens on a zone.
    struct Menu: Equatable {
        var zone: Zone
        /// Where it was clicked, in the drawing.
        var point: CGPoint
        /// The row under the pointer, whose result is drawn in place.
        var hovered: Action?
    }

    enum Action: Hashable {
        /// Hold the selected zones to the same width or height.
        case same(Axis)
        /// Drop the selected zones' constraints.
        case free
        case split(SplitDirection)
        case cells
    }

    /// True when any of the zones is held to another's width or height.
    static func isHeld(_ group: [Zone], in layout: Layout) -> Bool {
        group.contains { !layout.linked(to: $0, axis: .width).isEmpty || !layout.linked(to: $0, axis: .height).isEmpty }
    }

    init(layout: Layout, screen: ScreenMetrics, selected: Binding<[Zone]>, edit: @escaping ((inout Layout) -> Void) -> Void,
         initialMenu: Menu? = nil) {
        self.layout = layout
        self.screen = screen
        _selected = selected
        self.edit = edit
        _menu = State(initialValue: initialMenu)
    }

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

                ForEach(handles, id: \.self) { handle in
                    handleView(handle, size: size)
                }

                if menu != nil {
                    // A click anywhere else puts the menu away.
                    Color.clear.contentShape(Rectangle()).onTapGesture { self.menu = nil }
                }

                ForEach(changes, id: \.self) { unit in
                    previewView(scaled(unit.rect, size).insetBy(dx: gap / 2, dy: gap / 2))
                }

                if let menu {
                    menuCard(menu, size: size)
                }
            }
            .coordinateSpace(name: Self.space)
            .background(RightClick { point in
                guard let index = layout.zoneIndex(column: cell(at: point, size).column, row: cell(at: point, size).row) else { return }
                let zone = layout.zones[index]
                // As in Finder: a right-click outside the selection moves it.
                if !selected.contains(zone) { selected = [zone] }
                menu = Menu(zone: zone, point: point, hovered: nil)
            })
            .onChange(of: layout) { layout in
                menu = nil
                selected = selected.filter(layout.zones.contains)
            }
        }
    }

    /// A zone as it would be after the merge being dragged or the menu row
    /// under the pointer.
    private func previewView(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.28)))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }

    private struct UnitRect: Hashable {
        let x, y, width, height: Double

        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// The zones of the previewed layout that are not there now.
    private var changes: [UnitRect] {
        let hovered: Layout? = menu.flatMap { menu in menu.hovered.flatMap { result(of: $0, on: menu.zone) } }
        guard let preview = merged ?? hovered else { return [] }
        let existing = layout.zones.map { layout.unitRect(of: $0) }
        return preview.zones.map { preview.unitRect(of: $0) }
            .filter { rect in !existing.contains { abs($0.minX - rect.minX) + abs($0.minY - rect.minY) + abs($0.maxX - rect.maxX) + abs($0.maxY - rect.maxY) < 1e-6 } }
            .map { UnitRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    }

    /// Carries out a menu action; false when it cannot be done.
    private static func perform(_ action: Action, on zone: Zone, group: [Zone], in layout: inout Layout) -> Bool {
        switch action {
        case .same(let axis):
            guard layout.canSetSameSize(group, axis: axis) else { return false }
            return layout.setSameSize(group, axis: axis)
        case .free:
            guard isHeld(group, in: layout) else { return false }
            layout.free(group, axis: .width)
            layout.free(group, axis: .height)
            return true
        case .split(let direction):
            return layout.split(zone, direction)
        case .cells:
            guard zone.columnSpan * zone.rowSpan > 1 else { return false }
            layout.splitIntoCells(zone)
            return true
        }
    }

    /// The layout after a menu action, or nil when it cannot be done.
    private func result(of action: Action, on zone: Zone) -> Layout? {
        var copy = layout
        return Self.perform(action, on: zone, group: selected, in: &copy) ? copy : nil
    }

    private func menuCard(_ menu: Menu, size: CGSize) -> some View {
        let isMerged = menu.zone.columnSpan * menu.zone.rowSpan > 1
        let several = selected.count >= 2
        let held = Self.isHeld(selected, in: layout)
        let rows = 2 + (isMerged ? 1 : 0) + (several ? 2 : 0) + (held ? 1 : 0)
        let width: CGFloat = 240
        let height = CGFloat(rows) * 32 + (several || held ? 19 : 10)
        let x = max(0, min(menu.point.x + 6, size.width - width))
        let y = max(0, min(menu.point.y + 6, size.height - height))
        return VStack(spacing: 2) {
            if several {
                menuRow(.same(.width), "arrow.left.and.right", "Same Width", menu)
                menuRow(.same(.height), "arrow.up.and.down", "Same Height", menu)
            }
            if held { menuRow(.free, "lock.open", "Remove Size Constraints", menu) }
            if several || held { Divider().padding(.vertical, 3) }
            menuRow(.split(.leftAndRight), "rectangle.split.2x1", "Split Left and Right", menu)
            menuRow(.split(.topAndBottom), "rectangle.split.1x2", "Split Top and Bottom", menu)
            if isMerged { menuRow(.cells, "square.grid.2x2", "Split Into Cells", menu) }
        }
        .padding(5)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .offset(x: x, y: y)
    }

    /// Why a row is greyed out.
    private func obstacle(to action: Action) -> String {
        switch action {
        case .same(let axis):
            let spans = Set(selected.map { $0.span(axis) })
            let equal = spans.count < 2 || selected.dropFirst().allSatisfy { layout.linked(to: selected[0], axis: axis).contains($0) || $0.span(axis) == selected[0].span(axis) }
            return equal ? "Already" : "Not possible"
        case .free: return ""
        case .split, .cells: return "No room"
        }
    }

    private func menuRow(_ action: Action, _ symbol: String, _ title: String, _ menu: Menu) -> some View {
        let possible = result(of: action, on: menu.zone) != nil
        let hot = possible && menu.hovered == action
        return HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 20)
            Text(title)
            Spacer()
            if !possible { Text(obstacle(to: action)).font(.caption) }
        }
        .foregroundColor(hot ? .white : possible ? .primary : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(hot ? Color.accentColor : Color.clear))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                self.menu?.hovered = action
            } else if self.menu?.hovered == action {
                self.menu?.hovered = nil
            }
        }
        .onTapGesture {
            guard possible else { return }
            let zone = menu.zone, group = selected
            self.menu = nil
            edit { _ = Self.perform(action, on: zone, group: group, in: &$0) }
        }
    }

    private func zoneView(index: Int, zone: Zone, size: CGSize) -> some View {
        let unit = layout.unitRect(of: zone)
        let rect = scaled(unit, size).insetBy(dx: gap / 2, dy: gap / 2)
        let isSelected = selected.contains(zone) || menu?.zone == zone
        return RoundedRectangle(cornerRadius: 8)
            .fill(Color.accentColor.opacity(isSelected ? 0.4 : 0.22))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor.opacity(isSelected ? 1 : 0.7), lineWidth: isSelected ? 3 : 1.5))
            .overlay(label(index: index, zone: zone, unit: unit).padding(4))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
            .onTapGesture(count: 2) { edit { $0.splitIntoCells(zone) } }
            .onTapGesture {
                // Shift or Command adds to the selection, or takes away.
                if NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty {
                    selected = selected == [zone] ? [] : [zone]
                } else if let index = selected.firstIndex(of: zone) {
                    selected.remove(at: index)
                } else {
                    selected.append(zone)
                }
            }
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

/// Reports right-clicks and control-clicks on the view behind it, with the
/// point clicked measured from the top left. It watches the window's events
/// rather than sit in front of the drawing, where it would take the ordinary
/// clicks and drags as well.
private struct RightClick: NSViewRepresentable {
    let action: (CGPoint) -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) { view.action = action }

    final class Catcher: NSView {
        var action: ((CGPoint) -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, event.window === self.window,
                      event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                self.action?(point)
                return nil
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { stop() }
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
            // Opens on the display in front; the view follows displays as
            // they come and go.
            let view = LayoutEditorView(store: store, displays: Display.all(), initialDisplay: Display.current?.id)
            let created = NSWindow(contentViewController: NSHostingController(rootView: view))
            created.title = "Vyuha Layouts"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.isReleasedWhenClosed = false
            created.setContentSize(NSSize(width: 1040, height: 680))
            created.center()
            window = created
        }
        // A menu-bar app is never frontmost by itself.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
