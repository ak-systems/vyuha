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

    init(inMemory: Bool = false) {
        persists = !inMemory
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vyuha", isDirectory: true)
        url = folder.appendingPathComponent("layouts.json")

        guard persists, let data = try? Data(contentsOf: url) else {
            library = .standard
            return
        }
        if let saved = try? LayoutLibrary(data: data) {
            library = saved
        } else {
            // Unreadable, perhaps hand-edited: set it aside rather than
            // overwrite someone's layouts with the defaults.
            let aside = folder.appendingPathComponent("layouts.invalid.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            library = .standard
        }
    }

    var active: Layout { library.active }

    func activate(_ id: UUID) {
        guard library.layouts.contains(where: { $0.id == id }) else { return }
        library.activeID = id
        scheduleSave()
    }

    func update(_ id: UUID, _ change: (inout Layout) -> Void) {
        guard let index = library.layouts.firstIndex(where: { $0.id == id }) else { return }
        var layout = library.layouts[index]
        change(&layout)
        guard layout != library.layouts[index], layout.isValid else { return }
        library.layouts[index] = layout
        scheduleSave()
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

    /// The last layout cannot be removed. Returns the layout to select next.
    func remove(_ id: UUID) -> UUID? {
        guard library.layouts.count > 1, let index = library.layouts.firstIndex(where: { $0.id == id }) else { return id }
        library.layouts.remove(at: index)
        let next = library.layouts[min(index, library.layouts.count - 1)].id
        if library.activeID == id { library.activeID = next }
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
