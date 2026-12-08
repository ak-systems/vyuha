use crate::solve::{dot, Equation};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::HashSet;

/// A rectangle of grid cells that a window can be dropped on.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Zone {
    pub column: i64,
    pub row: i64,
    pub column_span: i64,
    pub row_span: i64,
}

impl Zone {
    pub fn new(column: i64, row: i64, column_span: i64, row_span: i64) -> Zone {
        Zone { column, row, column_span, row_span }
    }

    pub fn cell(column: i64, row: i64) -> Zone {
        Zone::new(column, row, 1, 1)
    }

    pub fn contains(&self, column: i64, row: i64) -> bool {
        column >= self.column && column < self.column + self.column_span && row >= self.row && row < self.row + self.row_span
    }

    /// The tracks the zone covers along one axis.
    pub fn span(&self, axis: Axis) -> Span {
        match axis {
            Axis::Width => Span { start: self.column, length: self.column_span },
            Axis::Height => Span { start: self.row, length: self.row_span },
        }
    }

    /// The zone moved to other tracks along one axis.
    fn with(&self, span: Span, axis: Axis) -> Zone {
        match axis {
            Axis::Width => Zone::new(span.start, self.row, span.length, self.row_span),
            Axis::Height => Zone::new(self.column, span.start, self.column_span, span.length),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Axis {
    Width,
    Height,
}

/// Which two halves a zone is split into.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SplitDirection {
    LeftAndRight,
    TopAndBottom,
}

impl SplitDirection {
    fn axis(self) -> Axis {
        if self == SplitDirection::LeftAndRight {
            Axis::Width
        } else {
            Axis::Height
        }
    }
}

/// A run of adjacent columns or rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Span {
    pub start: i64,
    pub length: i64,
}

impl Span {
    pub fn end(&self) -> i64 {
        self.start + self.length
    }
}

/// "These tracks together are as wide (or tall) as those": the tracks of one
/// zone and of another. Holds both ways.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct SizeConstraint {
    pub axis: Axis,
    pub a: Span,
    pub b: Span,
}

impl SizeConstraint {
    /// The same whichever of the two it was set from.
    fn unordered(&self) -> SizeConstraint {
        if self.a.start <= self.b.start {
            *self
        } else {
            SizeConstraint { axis: self.axis, a: self.b, b: self.a }
        }
    }
}

/// "This zone is this shape": its width over its height, in pixels on the
/// screen. What that asks of the tracks depends on the screen's own shape.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct AspectConstraint {
    pub zone: Zone,
    pub ratio: f64,
}

/// Either kind of constraint.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Constraint {
    Size(SizeConstraint),
    Aspect(AspectConstraint),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

/// A rectangle with its origin at the top-left and y growing downwards, as
/// every window system here reports one (Cocoa's y-up frames are flipped on
/// the way in).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    pub fn new(x: f64, y: f64, width: f64, height: f64) -> Rect {
        Rect { x, y, width, height }
    }

    pub fn right(&self) -> f64 {
        self.x + self.width
    }

    pub fn bottom(&self) -> f64 {
        self.y + self.height
    }

    /// Its left and top edges are inside, its right and bottom ones are not.
    pub fn contains(&self, point: Point) -> bool {
        point.x >= self.x && point.x < self.right() && point.y >= self.y && point.y < self.bottom()
    }

    pub fn inset(&self, dx: f64, dy: f64) -> Rect {
        Rect::new(self.x + dx, self.y + dy, self.width - 2.0 * dx, self.height - 2.0 * dy)
    }
}

fn default_screen_aspect() -> f64 {
    1.6
}

/// A named arrangement of zones: column and row tracks with relative sizes,
/// and zones that each cover one cell or a rectangle of merged cells.
/// Rows are numbered from the top.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Layout {
    pub id: String,
    pub name: String,
    /// Track sizes as fractions of the whole; each list sums to 1.
    pub columns: Vec<f64>,
    pub rows: Vec<f64>,
    /// Covers every cell exactly once, in reading order.
    pub zones: Vec<Zone>,
    /// Zones held to the same width or height as another.
    #[serde(default)]
    pub constraints: Vec<SizeConstraint>,
    /// Zones held to a shape.
    #[serde(default)]
    pub aspects: Vec<AspectConstraint>,
    /// The shape (width over height) of the screen area the tracks were last
    /// fitted to. On that screen they satisfy every constraint; for another,
    /// see `fitted`.
    #[serde(rename = "screenAspect", default = "default_screen_aspect")]
    pub screen_aspect: f64,
    /// Whatever else the file holds: kept, so a later version's additions
    /// survive a round trip through this one.
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

fn sum(values: &[f64]) -> f64 {
    values.iter().fold(0.0, |a, b| a + b)
}

fn normalised(weights: &[f64]) -> Vec<f64> {
    let total = sum(weights);
    weights.iter().map(|w| w / total).collect()
}

fn edges(weights: &[f64]) -> Vec<f64> {
    let mut edges = vec![0.0];
    for weight in weights {
        edges.push(edges[edges.len() - 1] + weight);
    }
    let last = edges.len() - 1;
    edges[last] = 1.0;
    edges
}

fn widths_of(interior: &[f64]) -> Vec<f64> {
    let mut edges = vec![0.0];
    edges.extend_from_slice(interior);
    edges.push(1.0);
    (0..edges.len() - 1).map(|i| edges[i + 1] - edges[i]).collect()
}

fn track_at(position: f64, edges: &[f64]) -> i64 {
    let index = (1..edges.len()).find(|&i| position < edges[i]).unwrap_or(edges.len() - 1) as i64;
    (index - 1).max(0).min(edges.len() as i64 - 2)
}

fn resized(weights: &[f64], count: usize) -> Vec<f64> {
    let mut result: Vec<f64> = weights.iter().take(count).copied().collect();
    let mean = sum(weights) / weights.len() as f64;
    while result.len() < count {
        result.push(mean);
    }
    normalised(&result)
}

fn sorted(mut zones: Vec<Zone>) -> Vec<Zone> {
    zones.sort_by_key(|z| (z.row, z.column));
    zones
}

fn cells(columns: usize, rows: usize) -> Vec<Zone> {
    (0..rows as i64).flat_map(|row| (0..columns as i64).map(move |column| Zone::cell(column, row))).collect()
}

fn same_set<T: PartialEq>(a: &[T], b: &[T]) -> bool {
    a.iter().all(|x| b.contains(x)) && b.iter().all(|x| a.contains(x))
}

impl Layout {
    pub const MAX_COLUMNS: usize = 8;
    pub const MAX_ROWS: usize = 6;
    /// The smallest a track may become, as a fraction of the screen.
    pub const MIN_TRACK: f64 = 0.05;
    /// The drop target is the centre of each zone: this fraction of its width
    /// and height. Dropping outside every target moves the window normally.
    pub const PAD_FRACTION: f64 = 0.5;

    /// Tracks of the given relative sizes. Without `zones`, one per cell.
    pub fn new(name: &str, columns: &[f64], rows: &[f64], zones: Option<Vec<Zone>>) -> Layout {
        Layout {
            id: crate::new_id(),
            name: name.to_string(),
            columns: normalised(columns),
            rows: normalised(rows),
            zones: sorted(zones.unwrap_or_else(|| cells(columns.len(), rows.len()))),
            constraints: Vec::new(),
            aspects: Vec::new(),
            screen_aspect: default_screen_aspect(),
            extra: Map::new(),
        }
    }

    /// Equal columns and rows, one zone per cell.
    pub fn grid(name: &str, columns: usize, rows: usize) -> Layout {
        Layout::new(name, &vec![1.0; columns], &vec![1.0; rows], None)
    }

    /// Files written before constraints existed have "mirror" switches
    /// instead, which kept the tracks the same size left and right (top and
    /// bottom): they become constraints between the zones on those tracks.
    pub(crate) fn adopt_legacy(&mut self) {
        for (key, axis) in [("mirrorColumns", Axis::Width), ("mirrorRows", Axis::Height)] {
            if self.extra.remove(key) != Some(Value::Bool(true)) {
                continue;
            }
            let count = self.tracks(axis).len() as i64;
            for track in 0..(count / 2) {
                let pair = SizeConstraint { axis, a: Span { start: track, length: 1 }, b: Span { start: count - 1 - track, length: 1 } };
                if !self.constraints.contains(&pair) {
                    self.constraints.push(pair);
                }
            }
            self.prune_constraints();
        }
    }

    // Geometry

    /// Track boundaries as fractions from the left: 0, …, 1.
    pub fn column_edges(&self) -> Vec<f64> {
        edges(&self.columns)
    }

    /// Track boundaries as fractions from the top: 0, …, 1.
    pub fn row_edges(&self) -> Vec<f64> {
        edges(&self.rows)
    }

    /// The zone in a unit square (for drawing a preview).
    pub fn unit_rect(&self, zone: &Zone) -> Rect {
        let (xs, ys) = (self.column_edges(), self.row_edges());
        let (c, r) = (zone.column as usize, zone.row as usize);
        Rect::new(xs[c], ys[r], xs[c + zone.column_span as usize] - xs[c], ys[r + zone.row_span as usize] - ys[r])
    }

    /// The zone in `area`. Track boundaries are rounded to whole units from
    /// the area's edges, so the zones tile it exactly.
    pub fn frame(&self, zone: &Zone, area: Rect) -> Rect {
        let (xs, ys) = (self.column_edges(), self.row_edges());
        let (c, r) = (zone.column as usize, zone.row as usize);
        let left = (area.width * xs[c]).round();
        let right = (area.width * xs[c + zone.column_span as usize]).round();
        let top = (area.height * ys[r]).round();
        let bottom = (area.height * ys[r + zone.row_span as usize]).round();
        Rect::new(area.x + left, area.y + top, right - left, bottom - top)
    }

    pub fn pad(&self, zone: &Zone, area: Rect) -> Rect {
        let f = self.frame(zone, area);
        let inset = (1.0 - Self::PAD_FRACTION) / 2.0;
        f.inset(f.width * inset, f.height * inset)
    }

    /// The zone whose drop target contains `point`, if any.
    pub fn zone_index_at(&self, point: Point, area: Rect) -> Option<usize> {
        self.zones.iter().position(|z| self.pad(z, area).contains(point))
    }

    pub fn zone_index(&self, column: i64, row: i64) -> Option<usize> {
        self.zones.iter().position(|z| z.contains(column, row))
    }

    /// The cell under a point of the unit square, clamped to the grid.
    pub fn cell_at_unit(&self, point: Point) -> (i64, i64) {
        (track_at(point.x, &self.column_edges()), track_at(point.y, &self.row_edges()))
    }

    // Editing

    pub fn set_track_count(&mut self, axis: Axis, count: i64) {
        let most = if axis == Axis::Width { Self::MAX_COLUMNS } else { Self::MAX_ROWS } as i64;
        let tracks = resized(self.tracks(axis), count.max(1).min(most) as usize);
        self.set_tracks(tracks, axis);
        self.refit();
        self.settle(axis);
    }

    /// Moves the boundary after track `index` to `position` (a fraction from
    /// the left or top). Other boundaries move only as far as the constraints
    /// make them, and the move stops where a track would become too small. A
    /// boundary they pin in place does not move.
    pub fn move_divider(&mut self, axis: Axis, index: i64, position: f64) {
        if let Some(moved) = self.moved(axis, index, position) {
            *self = moved;
        }
    }

    /// Merges everything between two cells into one zone. The merged
    /// rectangle grows to take in whole any zone it would otherwise cut.
    pub fn merge(&mut self, a: (i64, i64), b: (i64, i64)) {
        // Inclusive ranges of columns and of rows.
        let mut columns = (a.0.min(b.0), a.0.max(b.0));
        let mut rows = (a.1.min(b.1), a.1.max(b.1));
        let overlaps = |zone: &Zone, columns: (i64, i64), rows: (i64, i64)| {
            zone.column <= columns.1 && zone.column + zone.column_span > columns.0 && zone.row <= rows.1 && zone.row + zone.row_span > rows.0
        };
        let mut grew = true;
        while grew {
            grew = false;
            for zone in &self.zones {
                if !overlaps(zone, columns, rows) {
                    continue;
                }
                let c = (columns.0.min(zone.column), columns.1.max(zone.column + zone.column_span - 1));
                let r = (rows.0.min(zone.row), rows.1.max(zone.row + zone.row_span - 1));
                if c != columns || r != rows {
                    columns = c;
                    rows = r;
                    grew = true;
                }
            }
        }
        self.zones.retain(|zone| !overlaps(zone, columns, rows));
        self.zones.push(Zone::new(columns.0, rows.0, columns.1 - columns.0 + 1, rows.1 - rows.0 + 1));
        self.zones = sorted(std::mem::take(&mut self.zones));
        self.prune_constraints();
    }

    pub fn can_split(&self, zone: &Zone, direction: SplitDirection) -> bool {
        self.clone().split(zone, direction)
    }

    /// Splits one zone in two, leaving every other zone as it is. A zone
    /// already made of several tracks divides along the track boundary
    /// nearest its middle. A zone one track wide gets a new boundary through
    /// its middle: the track becomes two halves, and the other zones on it
    /// now span both. Returns false, changing nothing, when there is no room:
    /// the track limit is reached or a half would be below the minimum.
    pub fn split(&mut self, zone: &Zone, direction: SplitDirection) -> bool {
        let Some(index) = self.zones.iter().position(|z| z == zone) else { return false };
        let zone = *zone;
        let axis = direction.axis();
        let span = zone.span(axis);

        if span.length >= 2 {
            let edges = if axis == Axis::Width { self.column_edges() } else { self.row_edges() };
            let middle = (edges[span.start as usize] + edges[span.end() as usize]) / 2.0;
            let distance = |cut: i64| (edges[(span.start + cut) as usize] - middle).abs();
            let mut cut = 1;
            for candidate in 2..span.length {
                if distance(candidate) < distance(cut) {
                    cut = candidate;
                }
            }
            self.zones.remove(index);
            self.zones.push(zone.with(Span { start: span.start, length: cut }, axis));
            self.zones.push(zone.with(Span { start: span.start + cut, length: span.length - cut }, axis));
        } else {
            let mut sizes = self.tracks(axis).to_vec();
            let track = span.start;
            let most = if axis == Axis::Width { Self::MAX_COLUMNS } else { Self::MAX_ROWS };
            if sizes.len() >= most || sizes[track as usize] / 2.0 < Self::MIN_TRACK - 1e-9 {
                return false;
            }
            sizes[track as usize] /= 2.0;
            sizes.insert(track as usize, sizes[track as usize]);

            // Everything after the new boundary moves along by one track, and
            // whatever lay across the old track now covers both halves.
            let widened = |s: Span| {
                if s.start > track {
                    Span { start: s.start + 1, length: s.length }
                } else if s.end() > track {
                    Span { start: s.start, length: s.length + 1 }
                } else {
                    s
                }
            };
            self.zones.remove(index);
            self.zones = self.zones.iter().map(|z| z.with(widened(z.span(axis)), axis)).collect();
            self.zones.push(zone.with(Span { start: track, length: 1 }, axis));
            self.zones.push(zone.with(Span { start: track + 1, length: 1 }, axis));
            for constraint in &mut self.constraints {
                if constraint.axis == axis {
                    constraint.a = widened(constraint.a);
                    constraint.b = widened(constraint.b);
                }
            }
            for aspect in &mut self.aspects {
                aspect.zone = aspect.zone.with(widened(aspect.zone.span(axis)), axis);
            }
            self.set_tracks(sizes, axis);
        }
        self.zones = sorted(std::mem::take(&mut self.zones));
        self.prune_constraints();
        true
    }

    /// Splits a merged zone back into its cells.
    pub fn split_into_cells(&mut self, zone: &Zone) {
        let Some(index) = self.zones.iter().position(|z| z == zone) else { return };
        let zone = self.zones.remove(index);
        for row in zone.row..zone.row + zone.row_span {
            for column in zone.column..zone.column + zone.column_span {
                self.zones.push(Zone::cell(column, row));
            }
        }
        self.zones = sorted(std::mem::take(&mut self.zones));
        self.prune_constraints();
    }

    // Constraints

    /// Holds the zones to the same width (or height) as each other. The
    /// tracks move the least they can to make it so. Returns false, changing
    /// nothing, when they cannot be equal: fewer than two of them differ in
    /// their tracks, one lies inside another, it contradicts another
    /// constraint, or a track would have to become too small.
    pub fn set_same_size(&mut self, group: &[Zone], axis: Axis) -> bool {
        let Some(trial) = self.tying(group, axis) else { return false };
        if trial.constraints == self.constraints {
            return true; // held equal already
        }
        let Some(settled) = trial.settled() else { return false };
        *self = settled;
        true
    }

    /// True when holding them equal is possible and not so already.
    pub fn can_set_same_size(&self, group: &[Zone], axis: Axis) -> bool {
        match self.tying(group, axis) {
            Some(trial) => trial.constraints != self.constraints && trial.solved().is_some(),
            None => false,
        }
    }

    /// The constraints that stand in the way of holding them equal: with any
    /// one of these gone it could be done. Empty when it can be done already,
    /// and when it cannot be done whatever else is removed.
    pub fn obstacles_to_same_size(&self, group: &[Zone], axis: Axis) -> Vec<Constraint> {
        self.tying(group, axis).map(|trial| trial.obstacles_among(self)).unwrap_or_default()
    }

    /// The layout with the zones tied together and the tracks not yet moved,
    /// or `None` when fewer than two of the zones differ in their tracks.
    fn tying(&self, group: &[Zone], axis: Axis) -> Option<Layout> {
        let mut spans: Vec<Span> = Vec::new();
        for zone in group {
            if !self.zones.contains(zone) {
                return None;
            }
            if !spans.contains(&zone.span(axis)) {
                spans.push(zone.span(axis));
            }
        }
        if spans.len() < 2 {
            return None;
        }
        let mut trial = self.clone();
        for span in &spans[1..] {
            if !trial.linked_spans(spans[0], axis).contains(span) {
                trial.constraints.push(SizeConstraint { axis, a: spans[0], b: *span });
            }
        }
        Some(trial)
    }

    /// The shape a zone is held to, if any.
    pub fn aspect_of(&self, zone: &Zone) -> Option<f64> {
        self.aspects.iter().find(|a| a.zone == *zone).map(|a| a.ratio)
    }

    /// Holds each of the zones to a shape (width over height, on the screen
    /// the layout is fitted to); `None` lets them go. Returns false, changing
    /// nothing, when the tracks cannot be made to give that shape.
    pub fn set_aspect(&mut self, ratio: Option<f64>, group: &[Zone]) -> bool {
        let Some(ratio) = ratio else {
            self.aspects.retain(|a| !group.contains(&a.zone));
            return true;
        };
        match self.shaping(group, ratio).and_then(|trial| trial.settled()) {
            Some(settled) => {
                *self = settled;
                true
            }
            None => false,
        }
    }

    /// True when it is possible and not so already.
    pub fn can_set_aspect(&self, ratio: f64, group: &[Zone]) -> bool {
        match self.shaping(group, ratio) {
            Some(trial) => !same_set(&trial.aspects, &self.aspects) && trial.solved().is_some(),
            None => false,
        }
    }

    /// As `obstacles_to_same_size`, for a shape.
    pub fn obstacles_to_aspect(&self, ratio: f64, group: &[Zone]) -> Vec<Constraint> {
        self.shaping(group, ratio).map(|trial| trial.obstacles_among(self)).unwrap_or_default()
    }

    fn shaping(&self, group: &[Zone], ratio: f64) -> Option<Layout> {
        if !ratio.is_finite() || ratio <= 0.0 || group.is_empty() || !group.iter().all(|z| self.zones.contains(z)) {
            return None;
        }
        let mut trial = self.clone();
        trial.aspects.retain(|a| !group.contains(&a.zone));
        for zone in group {
            if !trial.aspects.iter().any(|a| a.zone == *zone) {
                trial.aspects.push(AspectConstraint { zone: *zone, ratio });
            }
        }
        Some(trial)
    }

    /// For a layout that cannot be solved: the constraints it shares with
    /// `original` any one of which, taken away, would let it be.
    fn obstacles_among(&self, original: &Layout) -> Vec<Constraint> {
        if self.solved().is_some() {
            return Vec::new();
        }
        let mut found = Vec::new();
        for constraint in &original.constraints {
            let mut trial = self.clone();
            trial.constraints.retain(|c| c != constraint);
            if trial.solved().is_some() {
                found.push(Constraint::Size(*constraint));
            }
        }
        for aspect in &original.aspects {
            if !self.aspects.contains(aspect) {
                continue;
            }
            let mut trial = self.clone();
            trial.aspects.retain(|a| a != aspect);
            if trial.solved().is_some() {
                found.push(Constraint::Aspect(*aspect));
            }
        }
        found
    }

    /// Fits the tracks to a screen of this shape (width over height), which
    /// matters only to zones held to a shape. Returns false when the
    /// constraints cannot all be met on such a screen; the tracks then stay
    /// as they were, and `unmet` says which constraints they break.
    pub fn fit(&mut self, aspect: f64) -> bool {
        if !aspect.is_finite() || aspect <= 0.0 {
            return false;
        }
        self.screen_aspect = aspect;
        if self.aspects.is_empty() {
            return true;
        }
        match self.settled() {
            Some(settled) => {
                *self = settled;
                true
            }
            None => false,
        }
    }

    pub fn fitted(&self, aspect: f64) -> Layout {
        let mut copy = self.clone();
        copy.fit(aspect);
        copy
    }

    /// The constraints the tracks do not meet on the screen they were last
    /// fitted to. Empty except after a `fit` that failed.
    pub fn unmet(&self) -> Vec<Constraint> {
        let x = self.interior();
        let all = self.constraints.iter().map(|c| Constraint::Size(*c)).chain(self.aspects.iter().map(|a| Constraint::Aspect(*a)));
        all.zip(self.equations())
            .filter(|(_, equation)| (dot(&equation.coefficients, &x) - equation.constant).abs() > 1e-6)
            .map(|(constraint, _)| constraint)
            .collect()
    }

    /// Drops every constraint on the zones' widths (or heights). The tracks
    /// stay where they are.
    pub fn free(&mut self, group: &[Zone], axis: Axis) {
        let spans: Vec<Span> = group.iter().map(|z| z.span(axis)).collect();
        self.constraints.retain(|c| !(c.axis == axis && (spans.contains(&c.a) || spans.contains(&c.b))));
    }

    /// Every zone held to the same size as `zone` on this axis, directly or
    /// through others.
    pub fn linked(&self, zone: &Zone, axis: Axis) -> Vec<Zone> {
        let span = zone.span(axis);
        let spans = self.linked_spans(span, axis);
        self.zones.iter().filter(|z| z.span(axis) != span && spans.contains(&z.span(axis))).copied().collect()
    }

    /// The sets of tracks held to the same size on this axis, each set in
    /// order, the sets in order of their first tracks.
    pub fn size_groups(&self, axis: Axis) -> Vec<Vec<Span>> {
        let mut groups: Vec<Vec<Span>> = Vec::new();
        for constraint in &self.constraints {
            if constraint.axis != axis || groups.iter().any(|g| g.contains(&constraint.a)) {
                continue;
            }
            let mut group: Vec<Span> = self.linked_spans(constraint.a, axis).into_iter().collect();
            group.sort_by_key(|s| (s.start, s.length));
            groups.push(group);
        }
        groups.sort_by_key(|g| (g[0].start, g[0].length));
        groups
    }

    /// The tracks held equal to `span`, itself included.
    fn linked_spans(&self, span: Span, axis: Axis) -> HashSet<Span> {
        let mut group = HashSet::from([span]);
        let mut grew = true;
        while grew {
            grew = false;
            for constraint in &self.constraints {
                if constraint.axis == axis && group.contains(&constraint.a) != group.contains(&constraint.b) {
                    group.insert(constraint.a);
                    group.insert(constraint.b);
                    grew = true;
                }
            }
        }
        group
    }

    /// True when the tracks are sane, the zones cover every cell exactly
    /// once, and the constraints name tracks that exist. Checked on anything
    /// read from disk or from a server.
    pub fn is_valid(&self) -> bool {
        let (nc, nr) = (self.columns.len(), self.rows.len());
        if !(1..=Self::MAX_COLUMNS).contains(&nc) || !(1..=Self::MAX_ROWS).contains(&nr) {
            return false;
        }
        if !self.columns.iter().chain(&self.rows).all(|v| *v > 0.0 && v.is_finite()) {
            return false;
        }
        if (sum(&self.columns) - 1.0).abs() >= 1e-6 || (sum(&self.rows) - 1.0).abs() >= 1e-6 {
            return false;
        }
        let mut covered = HashSet::new();
        for zone in &self.zones {
            if zone.column_span < 1 || zone.row_span < 1 || zone.column < 0 || zone.row < 0 {
                return false;
            }
            if zone.column + zone.column_span > nc as i64 || zone.row + zone.row_span > nr as i64 {
                return false;
            }
            for row in zone.row..zone.row + zone.row_span {
                for column in zone.column..zone.column + zone.column_span {
                    if !covered.insert(row * nc as i64 + column) {
                        return false;
                    }
                }
            }
        }
        if covered.len() != nc * nr {
            return false;
        }
        if !self.screen_aspect.is_finite() || self.screen_aspect <= 0.0 {
            return false;
        }
        if !self.aspects.iter().all(|a| self.zones.contains(&a.zone) && a.ratio.is_finite() && a.ratio > 0.0) {
            return false;
        }
        self.constraints.iter().all(|constraint| {
            let count = if constraint.axis == Axis::Width { nc } else { nr } as i64;
            [constraint.a, constraint.b].iter().all(|s| s.start >= 0 && s.length >= 1 && s.end() <= count)
        })
    }

    // Solving
    //
    // Everything is done on the interior track boundaries: the columns'
    // x₁ … xₙ₋₁ followed by the rows' (the outer two of each are fixed at 0
    // and 1). "Same size" is a linear equation in one axis's boundaries and a
    // shape is one across both, and a change is the smallest move of the
    // boundaries that satisfies the equations: a boundary nothing ties down
    // stays where it is, which is how a splitter is expected to behave.

    fn tracks(&self, axis: Axis) -> &[f64] {
        if axis == Axis::Width {
            &self.columns
        } else {
            &self.rows
        }
    }

    fn set_tracks(&mut self, tracks: Vec<f64>, axis: Axis) {
        if axis == Axis::Width {
            self.columns = tracks;
        } else {
            self.rows = tracks;
        }
    }

    fn interior(&self) -> Vec<f64> {
        let (xs, ys) = (edges(&self.columns), edges(&self.rows));
        let mut interior = xs[1..xs.len() - 1].to_vec();
        interior.extend_from_slice(&ys[1..ys.len() - 1]);
        interior
    }

    fn widths(&self, boundaries: &[f64]) -> (Vec<f64>, Vec<f64>) {
        let split = self.columns.len() - 1;
        (widths_of(&boundaries[..split]), widths_of(&boundaries[split..]))
    }

    /// The layout with its boundaries moved. An axis they leave where it was
    /// keeps its tracks to the last bit.
    fn adopting(&self, boundaries: &[f64]) -> Layout {
        let (columns, rows) = self.widths(boundaries);
        let mut copy = self.clone();
        if columns.iter().zip(&self.columns).any(|(a, b)| (a - b).abs() > 1e-12) {
            copy.columns = columns;
        }
        if rows.iter().zip(&self.rows).any(|(a, b)| (a - b).abs() > 1e-12) {
            copy.rows = rows;
        }
        copy
    }

    /// The equations the boundaries must satisfy: one per size constraint,
    /// then one per shape.
    fn equations(&self) -> Vec<Equation> {
        let (column_count, row_count) = (self.columns.len(), self.rows.len());
        let unknowns = column_count - 1 + row_count - 1;
        let mut result = Vec::new();
        for constraint in &self.constraints {
            let (n, offset) = if constraint.axis == Axis::Width { (column_count, 0) } else { (row_count, column_count - 1) };
            let mut equation = Equation::new(unknowns); // (a.end - a.start) - (b.end - b.start) = 0
            equation.add(1.0, constraint.a.end(), n, offset);
            equation.add(-1.0, constraint.a.start, n, offset);
            equation.add(-1.0, constraint.b.end(), n, offset);
            equation.add(1.0, constraint.b.start, n, offset);
            result.push(equation);
        }
        for aspect in &self.aspects {
            // width × screen width = ratio × height × screen height
            let (across, down) = (aspect.zone.span(Axis::Width), aspect.zone.span(Axis::Height));
            let scale = aspect.ratio / self.screen_aspect;
            let mut equation = Equation::new(unknowns);
            equation.add(1.0, across.end(), column_count, 0);
            equation.add(-1.0, across.start, column_count, 0);
            equation.add(-scale, down.end(), row_count, column_count - 1);
            equation.add(scale, down.start, row_count, column_count - 1);
            result.push(equation);
        }
        result
    }

    /// The boundaries after the smallest move that satisfies the equations,
    /// or `None` if they contradict each other or a track would be smaller
    /// than the minimum.
    fn solved(&self) -> Option<Vec<f64>> {
        let moved = Equation::nearest(&self.interior(), &self.equations())?;
        let (columns, rows) = self.widths(&moved);
        columns.iter().chain(&rows).all(|size| *size >= Self::MIN_TRACK - 1e-9).then_some(moved)
    }

    /// The layout with every constraint met, or `None` if that cannot be.
    fn settled(&self) -> Option<Layout> {
        self.solved().map(|boundaries| self.adopting(&boundaries))
    }

    /// Brings the layout back in line after a change along one axis. If the
    /// constraints can no longer be met the shapes are dropped, then that
    /// axis's size constraints, and as a last resort its tracks are made
    /// equal: the layout is never left broken.
    fn settle(&mut self, axis: Axis) {
        self.prune_constraints();
        if let Some(settled) = self.settled() {
            *self = settled;
            return;
        }
        self.aspects.clear();
        if let Some(settled) = self.settled() {
            *self = settled;
            return;
        }
        self.constraints.retain(|c| c.axis != axis);
        if let Some(settled) = self.settled() {
            *self = settled;
            return;
        }
        let count = self.tracks(axis).len();
        self.set_tracks(normalised(&vec![1.0; count]), axis);
    }

    fn moved(&self, axis: Axis, divider: i64, position: f64) -> Option<Layout> {
        if divider < 0 || divider >= self.tracks(axis).len() as i64 - 1 {
            return None;
        }
        let old = self.interior();

        let mut pin = Equation::new(old.len());
        pin.coefficients[(if axis == Axis::Width { 0 } else { self.columns.len() - 1 }) + divider as usize] = 1.0;
        pin.constant = position.max(0.0).min(1.0);
        let mut equations = self.equations();
        equations.push(pin);
        let target = Equation::nearest(&old, &equations)?;

        // The boundaries move in a straight line from old to target, so each
        // track's size is linear along the way: stop at the first one to
        // reach the minimum.
        let (before, after) = (self.widths(&old), self.widths(&target));
        let mut step: f64 = 1.0;
        for (a, b) in before.0.iter().chain(&before.1).zip(after.0.iter().chain(&after.1)) {
            if *b < Self::MIN_TRACK && b < a {
                step = step.min(((a - Self::MIN_TRACK) / (a - b)).max(0.0));
            }
        }
        if step <= 0.0 {
            return None;
        }
        let boundaries: Vec<f64> = old.iter().zip(&target).map(|(from, to)| from + step * (to - from)).collect();
        Some(self.adopting(&boundaries))
    }

    /// Constraints follow zones: one whose tracks no longer match a zone (it
    /// was merged, split or its tracks removed) is dropped rather than left
    /// to act unseen.
    pub(crate) fn prune_constraints(&mut self) {
        let zones = &self.zones;
        self.constraints.retain(|constraint| {
            let has = |span: Span| zones.iter().any(|z| z.span(constraint.axis) == span);
            constraint.a != constraint.b && has(constraint.a) && has(constraint.b)
        });
        self.aspects.retain(|a| zones.contains(&a.zone));
    }

    /// After the track counts change: clip zones to the grid, drop those now
    /// outside it, and give every uncovered cell its own zone.
    fn refit(&mut self) {
        let (nc, nr) = (self.columns.len() as i64, self.rows.len() as i64);
        let mut kept: Vec<Zone> = Vec::new();
        for zone in &self.zones {
            if zone.column < nc && zone.row < nr {
                let mut zone = *zone;
                zone.column_span = zone.column_span.min(nc - zone.column);
                zone.row_span = zone.row_span.min(nr - zone.row);
                kept.push(zone);
            }
        }
        for row in 0..nr {
            for column in 0..nc {
                if !kept.iter().any(|z| z.contains(column, row)) {
                    kept.push(Zone::cell(column, row));
                }
            }
        }
        self.zones = sorted(kept);
    }

    // The layouts offered

    /// The layouts a new installation starts with.
    pub fn presets() -> Vec<Layout> {
        vec![Self::named_grid(3, 2, None), Self::wide_centre(), Self::named_grid(2, 1, Some("Halves"))]
    }

    fn named_grid(columns: usize, rows: usize, name: Option<&str>) -> Layout {
        let default = format!("Grid {columns} \u{d7} {rows}");
        Layout::grid(name.unwrap_or(&default), columns, rows)
    }

    /// A half-width middle at full height between two stacked quarters.
    fn wide_centre() -> Layout {
        let mut wide = Layout::new("Wide Centre", &[1.0, 2.0, 1.0], &[1.0, 1.0], None);
        wide.merge((1, 0), (1, 1));
        let corner = |wide: &Layout, column: i64, row: i64| *wide.zones.iter().find(|z| z.column == column && z.row == row).expect("a corner zone");
        let (top_left, top_right, bottom_left) = (corner(&wide, 0, 0), corner(&wide, 2, 0), corner(&wide, 0, 1));
        wide.set_same_size(&[top_left, top_right], Axis::Width);
        wide.set_same_size(&[top_left, bottom_left], Axis::Height);
        wide
    }

    /// Layouts that suit a screen of this size in points, best first. What
    /// suits it is mostly its shape: an ultrawide has room for three or four
    /// columns that would be slivers on a laptop, and a portrait screen wants
    /// rows.
    pub fn recommended(width: f64, height: f64) -> Vec<Layout> {
        let grid = Self::named_grid;
        let aspect = width / height.max(1.0);
        if aspect < 1.0 {
            return vec![grid(1, 2, Some("Two Rows")), grid(1, 3, Some("Three Rows")), Layout::new("Tall Top", &[1.0], &[2.0, 1.0], None)];
        }
        if aspect >= 3.0 {
            return vec![grid(4, 1, Some("Four Columns")), grid(4, 2, None), Self::wide_centre(), grid(5, 1, Some("Five Columns")), grid(3, 1, Some("Thirds"))];
        }
        if aspect >= 1.9 {
            return vec![Self::wide_centre(), grid(3, 2, None), grid(3, 1, Some("Thirds")), grid(4, 1, Some("Four Columns")), grid(4, 2, None)];
        }
        let wide_left = Layout::new("Wide Left", &[2.0, 1.0], &[1.0], None);
        if width < 1800.0 {
            return vec![grid(2, 1, Some("Halves")), wide_left, grid(2, 2, Some("Quarters"))];
        }
        vec![grid(2, 1, Some("Halves")), grid(3, 1, Some("Thirds")), grid(2, 2, Some("Quarters")), wide_left, grid(3, 2, None)]
    }

    /// True when the two divide the screen the same way, whatever they are
    /// called.
    pub fn same_arrangement(&self, other: &Layout) -> bool {
        let unordered = |l: &Layout| l.constraints.iter().map(SizeConstraint::unordered).collect::<Vec<_>>();
        let close = |a: &[f64], b: &[f64]| a.len() == b.len() && a.iter().zip(b).all(|(x, y)| (x - y).abs() < 1e-6);
        self.zones == other.zones
            && same_set(&unordered(self), &unordered(other))
            && same_set(&self.aspects, &other.aspects)
            && close(&self.columns, &other.columns)
            && close(&self.rows, &other.rows)
    }
}
