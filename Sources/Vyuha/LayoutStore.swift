import Foundation
import VyuhaCore

/// The saved layouts, kept in
/// ~/Library/Application Support/Vyuha/layouts.json. Main thread only.
final class LayoutStore: ObservableObject {
    @Published private(set) var library: LayoutLibrary
    private let url: URL
    private var pendingSave: DispatchWorkItem?
    /// False for a store that only lives in memory (for previews).
    private let persists: Bool
    /// What the displays connected at launch are given, once: nothing; on a
    /// new install a layout that suits each; after an upgrade from a version
    /// where every display fell back to one layout, that layout.
    private enum Adoption { case none, suggested, active }
    private var adoption = Adoption.none

    init(inMemory: Bool = false) {
        persists = !inMemory
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vyuha", isDirectory: true)
        url = folder.appendingPathComponent("layouts.json")

        guard persists, let data = try? Data(contentsOf: url) else {
            library = .standard
            if persists { adoption = .suggested }
            return
        }
        if let saved = try? LayoutLibrary(data: data) {
            library = saved
            let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if file?["monitors"] == nil { adoption = .active }
        } else {
            // Unreadable, perhaps hand-edited: set it aside rather than
            // overwrite someone's layouts with the defaults.
            let aside = folder.appendingPathComponent("layouts.invalid.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            library = .standard
        }
    }

    /// The layout a display uses; nil when it has been given none.
    func layout(forDisplay key: String) -> Layout? {
        library.layout(forDisplay: key, model: Display.models[key])
    }

    func unassign(display key: String) {
        let before = library
        library.unassign(display: key, model: Display.models[key])
        if library != before { scheduleSave() }
    }

    /// Records the connected displays in the history of monitors.
    func note(_ displays: [Display]) {
        var changed = library
        let computer = Host.current().localizedName
        for display in displays {
            changed.see(id: display.id, name: display.name, width: Double(display.frame.width),
                        height: Double(display.frame.height), scale: Double(display.scale), computer: computer)
        }
        for display in displays where adoption != .none && changed.layout(forDisplay: display.id) == nil {
            var chosen = changed.active
            if adoption == .suggested,
               let suggestion = Layout.recommended(width: Double(display.frame.width), height: Double(display.frame.height)).first {
                if let saved = changed.layouts.first(where: { $0.sameArrangement(as: suggestion) }) {
                    chosen = saved
                } else {
                    chosen = suggestion
                    chosen.id = UUID()
                    changed.layouts.append(chosen)
                }
            }
            changed.assign(chosen.id, toDisplay: display.id)
        }
        if !displays.isEmpty { adoption = .none }
        guard changed != library else { return }
        library = changed
        scheduleSave()
    }

    func assign(_ id: UUID, toDisplay key: String) {
        let before = library
        library.assign(id, toDisplay: key, model: Display.models[key])
        if library != before { scheduleSave() }
    }

    func update(_ id: UUID, _ change: (inout Layout) -> Void) {
        guard let index = library.layouts.firstIndex(where: { $0.id == id }) else { return }
        var layout = library.layouts[index]
        change(&layout)
        guard layout != library.layouts[index], layout.isValid else { return }
        library.layouts[index] = layout
        scheduleSave()
    }

    /// Takes a whole library, as merged with the account's copy.
    func replace(_ merged: LayoutLibrary) {
        guard merged != library, !merged.layouts.isEmpty, merged.layouts.allSatisfy(\.isValid) else { return }
        library = merged
        scheduleSave()
    }

    /// Where the files are kept.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vyuha", isDirectory: true)
    }

    /// Adds a copy of `source`, or a plain 3 × 2 grid, after it in the list.
    func add(copying source: Layout?) -> UUID {
        var layout = source ?? Layout(name: "New Layout", columns: 3, rows: 2)
        layout.id = UUID()
        if let source { layout.name = source.name + " Copy" }
        let index = library.layouts.firstIndex { $0.id == source?.id }.map { $0 + 1 } ?? library.layouts.count
        library.layouts.insert(layout, at: index)
        scheduleSave()
        return layout.id
    }

    /// Adds a suggested layout to the end of the list.
    func add(_ suggestion: Layout) -> UUID {
        var layout = suggestion
        layout.id = UUID()
        library.layouts.append(layout)
        scheduleSave()
        return layout.id
    }

    /// The last layout cannot be removed. Returns the layout to select next.
    func remove(_ id: UUID) -> UUID? {
        guard let next = library.remove(id) else { return id }
        scheduleSave()
        return next
    }

    /// Dragging a divider changes the layout many times a second.
    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard persists else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try library.encoded().write(to: url, options: .atomic)
        } catch {
            NSLog("Vyuha: could not save layouts: \(error.localizedDescription)")
        }
    }
}
