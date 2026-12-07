import Foundation

public extension LayoutLibrary {
    /// Brings together this computer's library and the one kept for the
    /// account. `base` is what the two last agreed on, nil the first time.
    ///
    /// Each layout and each display's choice is settled on its own: whichever
    /// side changed it since `base` wins, and where both did, this computer's
    /// version does. Something removed on one side and untouched on the other
    /// stays removed. The first time, with nothing to compare against, the
    /// two are added together, and a local layout that is the same as a
    /// remote one in all but its identity gives way to it, so two computers
    /// that both start with the standard layouts do not end up with each
    /// twice.
    static func merged(base: LayoutLibrary?, local: LayoutLibrary, remote: LayoutLibrary) -> LayoutLibrary {
        var local = local
        if base == nil {
            // Fold local duplicates of remote layouts into the remote ones.
            for layout in local.layouts where !remote.layouts.contains(where: { $0.id == layout.id }) {
                guard let twin = remote.layouts.first(where: { $0.name == layout.name && $0.sameArrangement(as: layout) }) else { continue }
                local.layouts.removeAll { $0.id == layout.id }
                for (key, id) in local.assignments where id == layout.id { local.assignments[key] = twin.id }
                if local.activeID == layout.id { local.activeID = twin.id }
            }
        }

        func choose<Value: Equatable>(_ base: Value?, _ local: Value?, _ remote: Value?) -> Value? {
            if local == remote { return local }
            return local == base ? remote : local
        }
        func layout(_ id: UUID, in library: LayoutLibrary?) -> Layout? { library?.layouts.first { $0.id == id } }

        var result = local
        result.layouts = []
        let order = local.layouts.map(\.id) + remote.layouts.map(\.id).filter { id in !local.layouts.contains { $0.id == id } }
        for id in order {
            if let kept = choose(layout(id, in: base), layout(id, in: local), layout(id, in: remote)) { result.layouts.append(kept) }
        }
        guard !result.layouts.isEmpty else { return local } // never left with nothing

        var assignments: [String: UUID] = [:]
        for key in Set(local.assignments.keys).union(remote.assignments.keys) {
            let chosen = choose(base?.assignments[key], local.assignments[key], remote.assignments[key])
            if let chosen, result.layouts.contains(where: { $0.id == chosen }) { assignments[key] = chosen }
        }
        result.assignments = assignments

        let active = choose(base?.activeID, local.activeID, remote.activeID) ?? local.activeID
        result.activeID = result.layouts.contains { $0.id == active } ? active : result.layouts[0].id
        return result
    }
}
