use crate::layout::Layout;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, HashSet};
use std::time::{SystemTime, UNIX_EPOCH};

/// Now, as the libraries write a time: seconds since 2001-01-01T00:00:00Z.
pub fn apple_seconds() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0) - 978_307_200.0
}

/// A monitor the app has seen, on this computer or (through the account) on
/// another. Kept after it is unplugged, so it can still be given a layout.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Monitor {
    /// The system's name for this very monitor; what a layout is assigned to.
    pub id: String,
    pub name: String,
    /// The whole screen in points.
    pub width: f64,
    pub height: f64,
    /// Pixels per point.
    pub scale: f64,
    /// Seconds since 2001-01-01T00:00:00Z.
    #[serde(rename = "firstSeen")]
    pub first_seen: f64,
    #[serde(rename = "lastSeen")]
    pub last_seen: f64,
    /// The computer it was last seen on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub computer: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// A monitor's make and resolution in pixels.
pub fn model_name(name: &str, width: f64, height: f64, scale: f64) -> String {
    format!("model:{}@{}x{}", name, (width * scale).round() as i64, (height * scale).round() as i64)
}

impl Monitor {
    /// Its make and resolution. Monitors that share this count as the same
    /// monitor wherever they are plugged in, until one is given its own
    /// layout.
    pub fn model(&self) -> String {
        model_name(&self.name, self.width, self.height, self.scale)
    }
}

/// A screen connected now, as the window system describes it.
#[derive(Clone, Debug, PartialEq)]
pub struct Seen {
    pub id: String,
    pub name: String,
    /// The whole screen in points.
    pub width: f64,
    pub height: f64,
    pub scale: f64,
}

/// What the displays connected at launch are given, once.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Adoption {
    /// Nothing: a display starts unassigned.
    None,
    /// On a new install: a layout that suits each.
    Suggested,
    /// After an upgrade from a version where every display fell back to one
    /// layout: that layout.
    Active,
}

/// Every saved layout, and which one each display uses.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Library {
    pub layouts: Vec<Layout>,
    /// The layout chosen most recently. No display falls back to it.
    #[serde(rename = "activeID")]
    pub active_id: String,
    /// Monitor id, or a monitor's `model`, to the layout it uses.
    #[serde(default)]
    pub assignments: BTreeMap<String, String>,
    /// Every monitor seen, by id.
    #[serde(default)]
    pub monitors: BTreeMap<String, Monitor>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// A library that cannot be used: no layouts, or one whose zones do not
/// tile its grid.
#[derive(Debug, PartialEq, Eq)]
pub struct Invalid;

impl std::fmt::Display for Invalid {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the layouts cannot be read")
    }
}

impl std::error::Error for Invalid {}

impl Library {
    pub fn new(layouts: Vec<Layout>, active_id: String) -> Library {
        Library { layouts, active_id, assignments: BTreeMap::new(), monitors: BTreeMap::new(), extra: Map::new() }
    }

    pub fn standard() -> Library {
        let presets = Layout::presets();
        let active = presets[0].id.clone();
        Library::new(presets, active)
    }

    pub fn active(&self) -> &Layout {
        self.layout(&self.active_id).unwrap_or(&self.layouts[0])
    }

    pub fn layout(&self, id: &str) -> Option<&Layout> {
        self.layouts.iter().find(|l| l.id == id)
    }

    /// The layout a display uses, or `None` when it has been given none.
    /// `key` names the very monitor; `model`, if given, its make and
    /// resolution, which stands in when this monitor has no choice of its
    /// own: the same kind of screen on another computer uses the same layout.
    pub fn layout_for(&self, key: &str, model: Option<&str>) -> Option<&Layout> {
        let id = self.assignments.get(key).or_else(|| self.model_of(key, model).and_then(|m| self.assignments.get(&m)))?;
        self.layout(id)
    }

    fn model_of(&self, key: &str, model: Option<&str>) -> Option<String> {
        model.map(str::to_string).or_else(|| self.monitors.get(key).map(Monitor::model))
    }

    /// A layout may be given to any number of displays; a display has one.
    pub fn assign(&mut self, id: &str, key: &str, model: Option<&str>) {
        if self.layout(id).is_none() {
            return;
        }
        self.assignments.insert(key.to_string(), id.to_string());
        if let Some(model) = self.model_of(key, model) {
            self.assignments.insert(model, id.to_string());
        }
        self.active_id = id.to_string();
    }

    /// Leaves a display with no layout: windows do not snap on it.
    pub fn unassign(&mut self, key: &str, model: Option<&str>) {
        self.assignments.remove(key);
        if let Some(model) = self.model_of(key, model) {
            self.assignments.remove(&model);
        }
    }

    /// The monitors seen that use this layout, most recently seen first.
    pub fn monitors_using(&self, id: &str) -> Vec<&Monitor> {
        self.history().into_iter().filter(|m| self.layout_for(&m.id, None).map(|l| l.id.as_str()) == Some(id)).collect()
    }

    /// Every monitor seen, most recently seen first.
    pub fn history(&self) -> Vec<&Monitor> {
        let mut all: Vec<&Monitor> = self.monitors.values().collect();
        all.sort_by(|a, b| b.last_seen.total_cmp(&a.last_seen).then_with(|| b.id.cmp(&a.id)));
        all
    }

    /// Notes that a monitor is connected now. Its last-seen time moves only
    /// when it is half a day old, so a library is not rewritten (and synced)
    /// every time a screen wakes. Returns whether anything changed.
    pub fn see(&mut self, seen: &Seen, computer: Option<&str>, now: f64) -> bool {
        let Some(known) = self.monitors.get_mut(&seen.id) else {
            self.monitors.insert(
                seen.id.clone(),
                Monitor {
                    id: seen.id.clone(),
                    name: seen.name.clone(),
                    width: seen.width,
                    height: seen.height,
                    scale: seen.scale,
                    first_seen: now,
                    last_seen: now,
                    computer: computer.map(str::to_string),
                    extra: Map::new(),
                },
            );
            return true;
        };
        let before = known.clone();
        known.name = seen.name.clone();
        known.width = seen.width;
        known.height = seen.height;
        known.scale = seen.scale;
        if *known != before || known.computer.as_deref() != computer || now - known.last_seen > 12.0 * 60.0 * 60.0 {
            known.computer = computer.map(str::to_string);
            known.last_seen = now;
        }
        *known != before
    }

    /// Records the connected displays in the history of monitors, and gives
    /// those with no layout what `adoption` says. Returns whether anything
    /// changed.
    pub fn note(&mut self, displays: &[Seen], computer: Option<&str>, now: f64, adoption: Adoption) -> bool {
        let before = self.clone();
        for display in displays {
            self.see(display, computer, now);
        }
        if adoption != Adoption::None {
            for display in displays {
                if self.layout_for(&display.id, None).is_some() {
                    continue;
                }
                let mut chosen = self.active().id.clone();
                if adoption == Adoption::Suggested {
                    if let Some(suggestion) = Layout::recommended(display.width, display.height).into_iter().next() {
                        chosen = match self.layouts.iter().find(|l| l.same_arrangement(&suggestion)) {
                            Some(saved) => saved.id.clone(),
                            None => self.add(suggestion),
                        };
                    }
                }
                self.assign(&chosen, &display.id, None);
            }
        }
        *self != before
    }

    /// Changes one layout. A change that leaves it invalid is refused.
    /// Returns whether anything changed.
    pub fn update(&mut self, id: &str, change: impl FnOnce(&mut Layout)) -> bool {
        let Some(index) = self.layouts.iter().position(|l| l.id == id) else { return false };
        let mut layout = self.layouts[index].clone();
        change(&mut layout);
        if layout == self.layouts[index] || !layout.is_valid() {
            return false;
        }
        self.layouts[index] = layout;
        true
    }

    /// Adds a copy of the layout `source`, after it in the list, or a plain
    /// 3 × 2 grid at the end. Returns the new layout's id.
    pub fn add_copy(&mut self, source: Option<&str>) -> String {
        let found = source.and_then(|id| self.layouts.iter().position(|l| l.id == id));
        let mut layout = match found {
            Some(index) => {
                let mut copy = self.layouts[index].clone();
                copy.name = format!("{} Copy", copy.name);
                copy
            }
            None => Layout::grid("New Layout", 3, 2),
        };
        layout.id = crate::new_id();
        let id = layout.id.clone();
        self.layouts.insert(found.map(|i| i + 1).unwrap_or(self.layouts.len()), layout);
        id
    }

    /// Adds a suggested layout to the end of the list, under a new id.
    pub fn add(&mut self, suggestion: Layout) -> String {
        let mut layout = suggestion;
        layout.id = crate::new_id();
        let id = layout.id.clone();
        self.layouts.push(layout);
        id
    }

    /// Removes a layout; displays that used it are left unassigned. The last
    /// layout cannot be removed. Returns the layout now in its place in the
    /// list.
    pub fn remove(&mut self, id: &str) -> Option<String> {
        if self.layouts.len() <= 1 {
            return None;
        }
        let index = self.layouts.iter().position(|l| l.id == id)?;
        self.layouts.remove(index);
        let next = self.layouts[index.min(self.layouts.len() - 1)].id.clone();
        self.assignments.retain(|_, value| value != id);
        if self.active_id == id {
            self.active_id = next.clone();
        }
        Some(next)
    }

    /// True when it has layouts, every one valid, no id twice.
    pub fn is_valid(&self) -> bool {
        let ids: HashSet<&str> = self.layouts.iter().map(|l| l.id.as_str()).collect();
        !self.layouts.is_empty() && self.layouts.iter().all(Layout::is_valid) && ids.len() == self.layouts.len()
    }

    /// Reads a library, rejecting one with no layouts or with one whose zones
    /// do not tile its grid, rather than load something the app would
    /// misdraw. Identifiers are read in upper case, whichever way they were
    /// written.
    pub fn from_value(value: Value) -> Result<Library, Invalid> {
        let mut library: Library = serde_json::from_value(value).map_err(|_| Invalid)?;
        for layout in &mut library.layouts {
            layout.id = layout.id.to_uppercase();
            layout.adopt_legacy();
        }
        library.active_id = library.active_id.to_uppercase();
        for id in library.assignments.values_mut() {
            *id = id.to_uppercase();
        }
        if !library.is_valid() {
            return Err(Invalid);
        }
        let known: HashSet<String> = library.layouts.iter().map(|l| l.id.clone()).collect();
        if !known.contains(&library.active_id) {
            library.active_id = library.layouts[0].id.clone();
        }
        library.assignments.retain(|_, id| known.contains(id));
        Ok(library)
    }

    pub fn from_slice(data: &[u8]) -> Result<Library, Invalid> {
        Library::from_value(serde_json::from_slice(data).map_err(|_| Invalid)?)
    }

    pub fn to_value(&self) -> Value {
        serde_json::to_value(self).expect("a library is plain data")
    }

    /// As it is written to disk.
    pub fn encoded(&self) -> String {
        serde_json::to_string_pretty(self).expect("a library is plain data")
    }
}
