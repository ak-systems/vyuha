use crate::layout::Layout;
use crate::library::Library;
use std::collections::{BTreeMap, BTreeSet};

fn choose<T: PartialEq + Clone>(base: Option<&T>, local: Option<&T>, remote: Option<&T>) -> Option<T> {
    if local == remote {
        return local.cloned();
    }
    if local == base { remote.cloned() } else { local.cloned() }
}

impl Library {
    /// Brings together this computer's library and the one kept for the
    /// account. `base` is what the two last agreed on, `None` the first time.
    ///
    /// Each layout and each display's choice is settled on its own: whichever
    /// side changed it since `base` wins, and where both did, this computer's
    /// version does. Something removed on one side and untouched on the other
    /// stays removed. The first time, with nothing to compare against, the
    /// two are added together, and a local layout that is the same as a
    /// remote one in all but its identity gives way to it, so two computers
    /// that both start with the standard layouts do not end up with each
    /// twice.
    pub fn merged(base: Option<&Library>, local: &Library, remote: &Library) -> Library {
        let mut local = local.clone();
        if base.is_none() {
            // Fold local duplicates of remote layouts into the remote ones.
            for layout in local.layouts.clone() {
                if remote.layouts.iter().any(|l| l.id == layout.id) {
                    continue;
                }
                let Some(twin) = remote.layouts.iter().find(|l| l.name == layout.name && l.same_arrangement(&layout)) else { continue };
                local.layouts.retain(|l| l.id != layout.id);
                for id in local.assignments.values_mut() {
                    if *id == layout.id {
                        *id = twin.id.clone();
                    }
                }
                if local.active_id == layout.id {
                    local.active_id = twin.id.clone();
                }
            }
            // A monitor the account already has a layout for keeps that one,
            // not whatever this computer picked for it before signing in.
            for monitor in local.monitors.values() {
                let model = monitor.model();
                let Some(theirs) = remote.assignments.get(&monitor.id).or_else(|| remote.assignments.get(&model)) else { continue };
                local.assignments.insert(monitor.id.clone(), theirs.clone());
                local.assignments.insert(model.clone(), remote.assignments.get(&model).unwrap_or(theirs).clone());
            }
        }

        let find = |id: &str, library: Option<&Library>| -> Option<Layout> { library.and_then(|l| l.layout(id)).cloned() };

        let mut result = local.clone();
        result.layouts = Vec::new();
        let mut order: Vec<&str> = local.layouts.iter().map(|l| l.id.as_str()).collect();
        order.extend(remote.layouts.iter().map(|l| l.id.as_str()).filter(|id| local.layout(id).is_none()));
        for id in order {
            let (b, l, r) = (find(id, base), find(id, Some(&local)), find(id, Some(remote)));
            if let Some(kept) = choose(b.as_ref(), l.as_ref(), r.as_ref()) {
                result.layouts.push(kept);
            }
        }
        if result.layouts.is_empty() {
            return local; // never left with nothing
        }

        let mut assignments = BTreeMap::new();
        let keys: BTreeSet<&String> = local.assignments.keys().chain(remote.assignments.keys()).collect();
        for key in keys {
            let chosen = choose(base.and_then(|b| b.assignments.get(key)), local.assignments.get(key), remote.assignments.get(key));
            if let Some(chosen) = chosen {
                if result.layouts.iter().any(|l| l.id == chosen) {
                    assignments.insert(key.clone(), chosen);
                }
            }
        }
        result.assignments = assignments;

        // A monitor once seen stays seen: an older version of the app on
        // another computer does not know the history and would send none.
        result.monitors = local.monitors.clone();
        for (key, theirs) in &remote.monitors {
            let kept = match local.monitors.get(key) {
                None => theirs.clone(),
                Some(ours) => {
                    let mut kept = if theirs.last_seen > ours.last_seen { theirs.clone() } else { ours.clone() };
                    kept.first_seen = ours.first_seen.min(theirs.first_seen);
                    kept
                }
            };
            result.monitors.insert(key.clone(), kept);
        }

        let active = choose(base.map(|b| &b.active_id), Some(&local.active_id), Some(&remote.active_id)).unwrap_or_else(|| local.active_id.clone());
        result.active_id = if result.layouts.iter().any(|l| l.id == active) { active } else { result.layouts[0].id.clone() };
        result
    }
}
