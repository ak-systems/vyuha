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
    /// A shape typed in by hand, and what was wrong with it.
    @State private var customRatio = ""
    @State private var customNote: String?

    init(store: LayoutStore, displays: [Display], initialDisplay: String? = nil, initialSelection: UUID? = nil,
         initialZones: [Zone] = [], initialMenu: LayoutCanvas.Menu? = nil) {
        self.store = store
        let key = initialDisplay ?? displays.first?.id ?? ""
        _displays = State(initialValue: displays)
        _displayKey = State(initialValue: key)
        _selection = State(initialValue: initialSelection ?? store.layout(forDisplay: key)?.id ?? store.library.active.id)
        _zones = State(initialValue: initialZones)
        self.initialMenu = initialMenu
    }

    private var selected: Layout? {
        store.library.layouts.first { $0.id == selection }
    }

    /// Monitors seen before that are not connected now, latest first.
    private var remembered: [Display] {
        store.library.history.filter { monitor in !displays.contains { $0.id == monitor.id } }.map(Display.init)
    }

    /// When a remembered monitor was last connected, and where.
    private func lastSeen(_ key: String) -> String {
        guard let monitor = store.library.monitors[key] else { return "" }
        let day = monitor.lastSeen.formatted(date: .abbreviated, time: .omitted)
        return monitor.computer.map { "last seen \(day) on \($0)" } ?? "last seen \(day)"
    }

    /// The display being arranged.
    private var display: Display {
        displays.first { $0.id == displayKey } ?? remembered.first { $0.id == displayKey } ?? displays.first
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
        .onChange(of: zones) { _ in customNote = nil }
        .onChange(of: displayKey) { key in
            if let own = store.layout(forDisplay: key) { selection = own.id }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = Display.all()
            if !(displays + remembered).contains(where: { $0.id == displayKey }) { displayKey = displays.first?.id ?? "" }
        }
    }

    /// Which display is being arranged, and what it uses now.
    private var displayBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "display").foregroundColor(.secondary)
            if !remembered.isEmpty {
                // Monitors seen before can be arranged while unplugged.
                Picker("Display", selection: $displayKey) {
                    Section("Connected") { ForEach(displays) { Text($0.name).tag($0.id) } }
                    Section("Seen before") { ForEach(remembered) { Text("\($0.name), \($0.resolution)").tag($0.id) } }
                }
                .labelsHidden()
                .fixedSize()
            } else if displays.count > 1 {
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
            if !displays.contains(where: { $0.id == display.id }) {
                Text("Not connected, \(lastSeen(display.id))").foregroundColor(.secondary)
            }
            Spacer()
            if let used = store.layout(forDisplay: display.id) {
                Text("Uses \(used.name)").foregroundColor(.secondary)
            } else {
                Label("Unassigned: windows do not snap here", systemImage: "exclamationmark.circle")
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Every monitor that uses the layout, connected or not.
    private func users(of layout: Layout) -> [Display] {
        (displays + remembered).filter { store.layout(forDisplay: $0.id)?.id == layout.id }
    }

    /// Gives the layout to a display, or takes it away.
    private func use(_ id: UUID, on key: String, _ on: Bool) {
        if on {
            store.assign(id, toDisplay: key)
        } else if store.layout(forDisplay: key)?.id == id {
            store.unassign(display: key)
        }
    }

    /// The displays a layout is used on, each to be ticked or unticked: one
    /// layout may serve several.
    private func displaysMenu(_ layout: Layout) -> some View {
        let users = users(of: layout)
        let toggle: (Display) -> Toggle<Text> = { shown in
            Toggle(isOn: Binding(get: { store.layout(forDisplay: shown.id)?.id == layout.id },
                                 set: { use(layout.id, on: shown.id, $0) })) {
                Text(displays.contains { $0.id == shown.id } ? shown.name : "\(shown.name), \(shown.resolution)")
            }
        }
        return Menu {
            Section("Connected") { ForEach(displays) { toggle($0) } }
            if !remembered.isEmpty {
                Section("Seen before") { ForEach(remembered) { toggle($0) } }
            }
        } label: {
            if users.isEmpty {
                Label("Unassigned", systemImage: "exclamationmark.circle")
            } else {
                Label("Used on \(users.map(\.name).joined(separator: ", "))", systemImage: "display")
            }
        }
        .fixedSize()
        .help("Choose the displays that use this layout")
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
        } else {
            Text("Unassigned").font(.caption2).foregroundColor(.secondary).help("No display uses this layout")
        }
    }

    private func detail(_ saved: Layout) -> some View {
        let id = saved.id
        // Zones held to a shape depend on the display's own: show the layout
        // as it is on this one, and make every change on that footing.
        let aspect = Double(display.metrics.aspect)
        let layout = saved.fitted(toAspect: aspect)
        let edit: ((inout Layout) -> Void) -> Void = { change in
            store.update(id) {
                $0.fit(toAspect: aspect)
                change(&$0)
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Name", text: Binding(get: { layout.name }, set: { name in edit { $0.name = name } }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                if store.layout(forDisplay: display.id)?.id != id {
                    Button("Use on \(display.name)") { store.assign(id, toDisplay: display.id) }
                }
                displaysMenu(saved)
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

            LayoutCanvas(layout: layout, screen: display.metrics, selected: $zones, edit: edit, initialMenu: initialMenu)
                .aspectRatio(display.metrics.aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !layout.unmet.isEmpty {
                Label("On \(display.name) these cannot all hold: "
                      + layout.unmet.map { ConstraintText.describe($0, in: layout) }.joined(separator: ", ")
                      + ". The layout is shown, and used there, without them.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundColor(.orange)
            }

            constraintBar(layout, edit: edit)

            Text("Drag a line to resize. Drag from one zone to another to merge them. Right-click a zone to split it or match sizes.")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .padding(20)
        // A click on nothing in particular lets the selection go.
        .contentShape(Rectangle())
        .onTapGesture { zones = [] }
    }

    /// For the selected zones: hold them to the same width or height or to a
    /// shape, or let them go. Underneath, what stands in the way of a choice
    /// that is greyed out.
    @ViewBuilder
    private func constraintBar(_ layout: Layout, edit: @escaping ((inout Layout) -> Void) -> Void) -> some View {
        let group = zones.filter(layout.zones.contains)
        if group.isEmpty {
            Text("Click a zone to select it and Command-click to select more, then keep them the same width or height, or set an aspect ratio.")
                .font(.callout)
                .foregroundColor(.secondary)
        } else {
            let numbers = group.compactMap { layout.zones.firstIndex(of: $0) }.map { String($0 + 1) }.joined(separator: ", ")
            let notes = ConstraintText.notes(for: group, in: layout) + [customNote].compactMap { $0 }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(group.count == 1 ? "Zone \(numbers)" : "Zones \(numbers)").fontWeight(.semibold)
                    Button("Same Width") { edit { $0.setSameSize(group, axis: .width) } }
                        .disabled(!layout.canSetSameSize(group, axis: .width))
                    Button("Same Height") { edit { $0.setSameSize(group, axis: .height) } }
                        .disabled(!layout.canSetSameSize(group, axis: .height))
                    aspectMenu(layout, group, edit: edit)
                    TextField("W:H", text: $customRatio)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 62)
                        .help("An aspect ratio of your own, such as 5:4 or 1.85")
                        .onSubmit { setCustomRatio(layout, group, edit: edit) }
                    Button("Remove Constraints") {
                        edit {
                            $0.free(group, axis: .width)
                            $0.free(group, axis: .height)
                            $0.setAspect(nil, for: group)
                        }
                    }
                    .disabled(!LayoutCanvas.isHeld(group, in: layout))
                    Spacer()
                }
                if !notes.isEmpty {
                    Label(notes.joined(separator: "  ·  "), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundColor(.orange)
                }
            }
        }
    }

    /// The usual shapes. One that cannot be given says why in its title.
    private func aspectMenu(_ layout: Layout, _ group: [Zone], edit: @escaping ((inout Layout) -> Void) -> Void) -> some View {
        let current = Set(group.map { layout.aspect(of: $0) })
        let title = current.count == 1 ? (current.first!.map { "Aspect \(ConstraintText.name($0))" } ?? "Aspect Ratio") : "Aspect: mixed"
        return Menu(title) {
            ForEach(ConstraintText.presets, id: \.name) { preset in
                let reason = ConstraintText.obstacle(toAspect: preset.ratio, for: group, in: layout)
                Button(reason.map { "\(preset.name) (\($0))" } ?? preset.name) { edit { $0.setAspect(preset.ratio, for: group) } }
                    .disabled(reason != nil)
            }
            Divider()
            Button("Any Aspect Ratio") { edit { $0.setAspect(nil, for: group) } }
                .disabled(current == [nil])
        }
        .fixedSize()
        .help("Hold the selected zones to a width-to-height ratio on every display")
    }

    private func setCustomRatio(_ layout: Layout, _ group: [Zone], edit: ((inout Layout) -> Void) -> Void) {
        guard let ratio = ConstraintText.parse(customRatio) else {
            customNote = "Enter an aspect ratio like 5:4 or 1.85"
            return
        }
        if let reason = ConstraintText.obstacle(toAspect: ratio, for: group, in: layout), reason != "set" {
            customNote = "\(ConstraintText.name(ratio)) \(reason)"
            return
        }
        customNote = nil
        customRatio = ""
        edit { $0.setAspect(ratio, for: group) }
    }
}

/// How constraints are written out for the user.
enum ConstraintText {
    static let presets: [(name: String, ratio: Double)] = [
        ("16:9", 16.0 / 9), ("16:10", 1.6), ("3:2", 1.5), ("4:3", 4.0 / 3), ("1:1", 1),
        ("21:9", 21.0 / 9), ("3:4", 0.75), ("9:16", 9.0 / 16),
    ]

    static func name(_ ratio: Double) -> String {
        if let preset = presets.first(where: { abs($0.ratio - ratio) < 1e-6 }) { return preset.name }
        for height in 1...20 {
            let width = ratio * Double(height)
            if abs(width - width.rounded()) < 1e-6 { return "\(Int(width.rounded())):\(height)" }
        }
        return String(format: "%.2f:1", ratio)
    }

    /// "16:9", "16/9", "16 x 9" or "1.78".
    static func parse(_ text: String) -> Double? {
        let parts = text.split(whereSeparator: { ":/x×".contains($0) }).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        let ratio: Double?
        switch parts.count {
        case 1: ratio = parts[0]
        case 2: ratio = parts[0].flatMap { width in parts[1].map { width / $0 } }
        default: ratio = nil
        }
        return ratio.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// The zones a constraint is about.
    static func zones(of constraint: Constraint, in layout: Layout) -> [Zone] {
        switch constraint {
        case .size(let size): return layout.zones.filter { [size.a, size.b].contains($0.span(size.axis)) }
        case .aspect(let aspect): return [aspect.zone]
        }
    }

    /// Tracks held to the same size, and the letter they go by in the
    /// drawing. Letters run on from widths to heights, so each is used once.
    struct Group {
        let axis: Axis
        let spans: [Span]
        let letter: String
        let color: Color
    }

    private static let colors: [Color] = [.purple, .teal, .green, .indigo, .brown, .pink]

    static func groups(in layout: Layout) -> [Group] {
        let all = [Axis.width, .height].flatMap { axis in layout.sizeGroups(axis).map { (axis, $0) } }
        return all.enumerated().map { index, group in
            Group(axis: group.0, spans: group.1, letter: String(UnicodeScalar(UInt8(65 + index % 26))),
                  color: colors[index % colors.count])
        }
    }

    /// "width A" or "zone 2 at 16:9".
    static func describe(_ constraint: Constraint, in layout: Layout) -> String {
        func number(_ zone: Zone?) -> String { zone.flatMap(layout.zones.firstIndex(of:)).map { String($0 + 1) } ?? "?" }
        switch constraint {
        case .size(let size):
            let letter = groups(in: layout).first { $0.axis == size.axis && $0.spans.contains(size.a) }?.letter ?? "?"
            return "\(size.axis == .width ? "width" : "height") \(letter)"
        case .aspect(let aspect):
            return "zone \(number(aspect.zone)) at \(name(aspect.ratio))"
        }
    }

    private static func blame(_ obstacles: [Constraint], in layout: Layout) -> String {
        obstacles.isEmpty ? "not possible here" : "conflicts with " + obstacles.map { describe($0, in: layout) }.joined(separator: ", ")
    }

    /// Why the zones cannot be given this shape: nil when they can, "set"
    /// when they have it.
    static func obstacle(toAspect ratio: Double, for group: [Zone], in layout: Layout) -> String? {
        if layout.canSetAspect(ratio, for: group) { return nil }
        if group.allSatisfy({ layout.aspect(of: $0).map { abs($0 - ratio) < 1e-9 } ?? false }) { return "set" }
        return blame(layout.obstacles(toAspect: ratio, for: group), in: layout)
    }

    /// Why the zones cannot be held to the same size: nil when they can or
    /// there is nothing to hold, "already" when they are.
    static func obstacle(toSameSize group: [Zone], axis: Axis, in layout: Layout) -> String? {
        if layout.canSetSameSize(group, axis: axis) || Set(group.map { $0.span(axis) }).count < 2 { return nil }
        var trial = layout
        if trial.setSameSize(group, axis: axis) { return "already" }
        return blame(layout.obstacles(toSameSize: group, axis: axis), in: layout)
    }

    /// What to say under the buttons about the ones greyed out by a conflict.
    static func notes(for group: [Zone], in layout: Layout) -> [String] {
        [("Same width", Axis.width), ("Same height", .height)].compactMap { title, axis in
            guard let reason = obstacle(toSameSize: group, axis: axis, in: layout), reason != "already" else { return nil }
            return "\(title) \(reason)"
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
        /// Hold the selected zones to a shape.
        case aspect(Double)
        /// Drop the selected zones' constraints.
        case free
        case split(SplitDirection)
        case cells
    }

    /// True when any of the zones is held to another's width or height.
    static func isHeld(_ group: [Zone], in layout: Layout) -> Bool {
        group.contains {
            !layout.linked(to: $0, axis: .width).isEmpty || !layout.linked(to: $0, axis: .height).isEmpty || layout.aspect(of: $0) != nil
        }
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
            .background(RightClick(elsewhere: { menu = nil }) { point in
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
        case .aspect(let ratio):
            guard layout.canSetAspect(ratio, for: group) else { return false }
            return layout.setAspect(ratio, for: group)
        case .free:
            guard isHeld(group, in: layout) else { return false }
            layout.free(group, axis: .width)
            layout.free(group, axis: .height)
            layout.setAspect(nil, for: group)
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
        let rows = 3 + (isMerged ? 1 : 0) + (several ? 2 : 0) + (held ? 1 : 0)
        let width: CGFloat = 330
        let height = CGFloat(rows) * 32 + 19
        let x = max(0, min(menu.point.x + 6, size.width - width))
        let y = max(0, min(menu.point.y + 6, size.height - height))
        return VStack(spacing: 2) {
            if several {
                menuRow(.same(.width), "arrow.left.and.right", "Same Width", menu)
                menuRow(.same(.height), "arrow.up.and.down", "Same Height", menu)
            }
            HStack(spacing: 5) {
                Image(systemName: "aspectratio").frame(width: 20)
                Text("Aspect")
                Spacer()
                ForEach(["16:9", "16:10", "4:3", "1:1", "9:16"], id: \.self) { name in
                    chip(name, ConstraintText.presets.first { $0.name == name }!.ratio, menu)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            if held { menuRow(.free, "lock.open", "Remove Constraints", menu) }
            Divider().padding(.vertical, 3)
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
            return (ConstraintText.obstacle(toSameSize: selected, axis: axis, in: layout) ?? "already").capitalisedFirst
        case .aspect(let ratio):
            return (ConstraintText.obstacle(toAspect: ratio, for: selected, in: layout) ?? "").capitalisedFirst
        case .free: return ""
        case .split, .cells: return "No room"
        }
    }

    /// One shape in the menu: tinted when the selection has it.
    private func chip(_ name: String, _ ratio: Double, _ menu: Menu) -> some View {
        let action = Action.aspect(ratio)
        let possible = result(of: action, on: menu.zone) != nil
        let current = selected.allSatisfy { zone in layout.aspect(of: zone).map { abs($0 - ratio) < 1e-9 } ?? false }
        let hot = possible && menu.hovered == action
        let label = Text(name)
            .font(.callout)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .foregroundColor(hot ? .white : possible || current ? .primary : .secondary.opacity(0.6))
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(hot ? Color.accentColor : current ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.07)))
            .help(possible || current ? "" : obstacle(to: action))
        return wired(label, action, possible: possible, zone: menu.zone)
    }

    /// Hovering shows what the action would do; a click does it.
    private func wired<Content: View>(_ content: Content, _ action: Action, possible: Bool, zone: Zone) -> some View {
        content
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
                let group = selected
                self.menu = nil
                edit { _ = Self.perform(action, on: zone, group: group, in: &$0) }
            }
    }

    private func menuRow(_ action: Action, _ symbol: String, _ title: String, _ menu: Menu) -> some View {
        let possible = result(of: action, on: menu.zone) != nil
        let hot = possible && menu.hovered == action
        let row = HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 20)
            Text(title).fixedSize()
            Spacer()
            if !possible { Text(obstacle(to: action)).font(.caption).lineLimit(1).truncationMode(.tail) }
        }
        .foregroundColor(hot ? .white : possible ? .primary : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(hot ? Color.accentColor : Color.clear))
        .help(possible ? "" : obstacle(to: action))
        return wired(row, action, possible: possible, zone: menu.zone)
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
            .overlay(marks(for: zone))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
            // One tap gesture only: with a double-click gesture beside it, every
            // click would wait out the double-click time before selecting.
            .onTapGesture {
                // Command (or Shift) adds to the selection, or takes away.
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
        // Same-size groups are drawn as lettered arrows (see `marks`); a
        // ratio is written out. One this display cannot meet is in orange.
        let links = [layout.aspect(of: zone).map { "▭ \(ConstraintText.name($0))" }].compactMap { $0 }
        let broken = layout.unmet.contains {
            if case .aspect(let aspect) = $0 { return aspect.zone == zone }
            return false
        }
        return VStack(spacing: 2) {
            Text("\(index + 1)").font(.title2.weight(.semibold))
            Text("\(percent(unit.width)) × \(percent(unit.height))").font(.caption)
            Text(pixels).font(.caption).foregroundColor(.secondary)
            if !links.isEmpty {
                Text((broken ? "⚠ " : "") + links.joined(separator: "   "))
                    .font(.caption.weight(.medium))
                    .foregroundColor(broken ? .orange : .accentColor)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    /// A lettered arrow along the bottom of a zone whose width is held equal
    /// to others', and one up its left side for its height. Zones with the
    /// same letter are the same size.
    private func marks(for zone: Zone) -> some View {
        let groups = ConstraintText.groups(in: layout)
        let across = groups.first { $0.axis == .width && $0.spans.contains(zone.span(.width)) }
        let down = groups.first { $0.axis == .height && $0.spans.contains(zone.span(.height)) }
        return ZStack {
            if let across {
                DimensionMark(group: across, broken: isBroken(across))
                    .frame(height: 16)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            if let down {
                DimensionMark(group: down, broken: isBroken(down))
                    .frame(width: 16)
                    .padding(.vertical, 10)
                    .padding(.leading, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .allowsHitTesting(false)
    }

    /// True when this display cannot keep the group equal.
    private func isBroken(_ group: ConstraintText.Group) -> Bool {
        layout.unmet.contains {
            if case .size(let size) = $0 { return size.axis == group.axis && group.spans.contains(size.a) }
            return false
        }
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

/// A dimension line with an arrowhead at each end and the group's letter in
/// the middle: across for a width, up and down for a height.
private struct DimensionMark: View {
    let group: ConstraintText.Group
    let broken: Bool

    var body: some View {
        let color = broken ? Color.orange : group.color
        ZStack {
            Arrow(vertical: group.axis == .height).stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            Text(broken ? "⚠ \(group.letter)" : group.letter)
                .font(.caption2.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(color))
        }
        .help("\(group.axis == .width ? "Width" : "Height") \(group.letter): zones with this mark are the same \(group.axis == .width ? "width" : "height")")
    }

    private struct Arrow: Shape {
        let vertical: Bool

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let head: CGFloat = 4
            if vertical {
                let x = rect.midX
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
                for (y, direction) in [(rect.minY, CGFloat(1)), (rect.maxY, -1)] {
                    path.move(to: CGPoint(x: x - head, y: y + direction * head))
                    path.addLine(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x + head, y: y + direction * head))
                }
            } else {
                let y = rect.midY
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
                for (x, direction) in [(rect.minX, CGFloat(1)), (rect.maxX, -1)] {
                    path.move(to: CGPoint(x: x + direction * head, y: y - head))
                    path.addLine(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x + direction * head, y: y + head))
                }
            }
            return path
        }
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
    /// A click of any kind in the window but outside the view.
    let elsewhere: () -> Void
    let action: (CGPoint) -> Void

    init(elsewhere: @escaping () -> Void, action: @escaping (CGPoint) -> Void) {
        self.elsewhere = elsewhere
        self.action = action
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.action = action
        view.elsewhere = elsewhere
    }

    final class Catcher: NSView {
        var action: ((CGPoint) -> Void)?
        var elsewhere: (() -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else {
                    self.elsewhere?()
                    return event
                }
                guard event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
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

private extension String {
    var capitalisedFirst: String { prefix(1).uppercased() + dropFirst() }
}
