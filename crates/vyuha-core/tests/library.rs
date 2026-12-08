//! The original suite's checks of geometry, the library on disk, merging two
//! libraries and the history of monitors.
use serde_json::{json, Value};
use vyuha_core::{is_newer, new_id, Adoption, Axis, Layout, Library, Point, Rect, Seen, SizeConstraint, Span};

fn close(a: &[f64], b: &[f64]) -> bool {
    a.len() == b.len() && a.iter().zip(b).all(|(x, y)| (x - y).abs() < 1e-9)
}

fn seen(id: &str, name: &str, width: f64, height: f64, scale: f64) -> Seen {
    Seen { id: id.into(), name: name.into(), width, height, scale }
}

fn names(library: &Library) -> Vec<&str> {
    library.layouts.iter().map(|l| l.name.as_str()).collect()
}

#[test]
fn every_preset_tiles_every_area_exactly() {
    // A 52" display minus a menu bar, a display left of the primary, and one
    // whose size divides by neither 3 nor 2.
    let areas = [Rect::new(0.0, 0.0, 6144.0, 2535.0), Rect::new(-1920.0, 37.0, 1920.0, 1043.0), Rect::new(0.0, 0.0, 1000.0, 701.0)];
    for layout in Layout::presets() {
        assert!(layout.is_valid(), "{} is valid", layout.name);
        for area in areas {
            let frames: Vec<Rect> = layout.zones.iter().map(|z| layout.frame(z, area)).collect();
            let total: f64 = frames.iter().map(|f| f.width * f.height).sum();
            assert_eq!(total, area.width * area.height, "{}: zones cover the area exactly", layout.name);
            for (i, a) in frames.iter().enumerate() {
                assert!(a.x >= area.x && a.y >= area.y && a.right() <= area.right() && a.bottom() <= area.bottom(), "zone {i} inside the area");
                assert!([a.x, a.y, a.width, a.height].iter().all(|v| *v == v.round()), "zone {i} on whole units");
                for b in &frames[i + 1..] {
                    let overlap = (a.right().min(b.right()) - a.x.max(b.x)).max(0.0) * (a.bottom().min(b.bottom()) - a.y.max(b.y)).max(0.0);
                    assert_eq!(overlap, 0.0, "zones do not overlap");
                }
                let centre = Point { x: a.x + a.width / 2.0, y: a.y + a.height / 2.0 };
                assert_eq!(layout.zone_index_at(centre, area), Some(i), "the centre of zone {i} hits it");
                assert_eq!(layout.zone_index_at(Point { x: a.x + 2.0, y: a.y + 2.0 }, area), None, "a corner of zone {i} is free");
            }
            assert_eq!(layout.zone_index_at(Point { x: area.x - 10.0, y: area.y + area.height / 2.0 }, area), None, "outside the area is free");
        }
    }
}

#[test]
fn the_grid_reads_row_by_row_from_the_top_left() {
    let grid = Layout::grid("g", 3, 2);
    let area = Rect::new(0.0, 0.0, 6144.0, 2535.0);
    let frames: Vec<Rect> = grid.zones.iter().map(|z| grid.frame(z, area)).collect();
    assert_eq!(frames.len(), 6);
    assert!(frames[0].x == 0.0 && frames[0].y == 0.0, "zone 0 is top-left");
    assert!(frames[2].right() == area.right() && frames[2].y == 0.0, "zone 2 is top-right");
    assert!(frames[3].x == 0.0 && frames[3].bottom() == area.bottom(), "zone 3 is bottom-left");
    assert!(frames.iter().all(|f| f.width == 2048.0), "equal widths");
    assert!(frames.iter().all(|f| (f.height - area.height / 2.0).abs() <= 1.0), "equal heights");
}

#[test]
fn wide_centre_has_equal_sides_around_a_full_height_middle() {
    let wide = &Layout::presets()[1];
    assert!(close(&wide.columns, &[0.25, 0.5, 0.25]));
    assert_eq!(wide.zones.len(), 5);
    let area = Rect::new(0.0, 0.0, 4000.0, 2000.0);
    let middle = wide.zones.iter().find(|z| z.column == 1).unwrap();
    assert_eq!(wide.frame(middle, area), Rect::new(1000.0, 0.0, 2000.0, 2000.0));
    assert_eq!(wide.frame(&wide.zones[0], area), Rect::new(0.0, 0.0, 1000.0, 1000.0));
    assert_eq!(wide.unit_rect(middle), Rect::new(0.25, 0.0, 0.5, 1.0));
    assert_eq!(wide.cell_at_unit(Point { x: 0.9, y: 0.6 }), (2, 1));
    assert_eq!(wide.cell_at_unit(Point { x: 1.5, y: -0.2 }), (2, 0), "a point outside clamps to the grid");
}

#[test]
fn dividers_move_only_what_the_constraints_make_them() {
    let mut l = Layout::grid("m", 3, 2);
    l.move_divider(Axis::Width, 0, 0.2);
    let third = 1.0 / 3.0;
    assert!(close(&l.columns, &[0.2, 2.0 * third - 0.2, third]), "only the two neighbours change: {:?}", l.columns);

    assert!(l.set_same_size(&[l.zones[0], l.zones[2]], Axis::Width));
    assert!((l.columns[0] - l.columns[2]).abs() < 1e-9);
    l.move_divider(Axis::Width, 0, 0.2);
    assert!(close(&l.columns, &[0.2, 0.6, 0.2]), "the right side follows: {:?}", l.columns);
    l.move_divider(Axis::Width, 1, 0.7);
    assert!(close(&l.columns, &[0.3, 0.4, 0.3]));
    l.move_divider(Axis::Width, 0, 0.49);
    assert!(close(&l.columns, &[0.475, 0.05, 0.475]), "the middle keeps the minimum width: {:?}", l.columns);
    l.move_divider(Axis::Width, 0, 0.0);
    assert!(close(&l.columns, &[0.05, 0.9, 0.05]), "the sides keep the minimum width: {:?}", l.columns);

    l.set_same_size(&[l.zones[0], l.zones[3]], Axis::Height);
    let rows = l.rows.clone();
    l.move_divider(Axis::Height, 0, 0.3);
    assert_eq!(l.rows, rows, "the line between two rows held equal does not move");
    l.free(&[l.zones[0]], Axis::Height);
    l.move_divider(Axis::Height, 0, 0.3);
    assert!(close(&l.rows, &[0.3, 0.7]));

    let mut four = Layout::grid("f", 4, 1);
    four.set_same_size(&[four.zones[0], four.zones[3]], Axis::Width);
    four.set_same_size(&[four.zones[1], four.zones[2]], Axis::Width);
    four.move_divider(Axis::Width, 0, 0.1);
    assert!(close(&four.columns, &[0.1, 0.4, 0.4, 0.1]));
    four.move_divider(Axis::Width, 0, 0.9);
    assert!(close(&four.columns, &[0.45, 0.05, 0.05, 0.45]), "the outer divider stops before the centre");
    four.move_divider(Axis::Width, 7, 0.5);
    assert!(close(&four.columns, &[0.45, 0.05, 0.05, 0.45]), "a divider that does not exist is ignored");
    assert!(four.is_valid());
    four.move_divider(Axis::Width, 0, 0.1);
    let all = four.zones.clone();
    assert!(four.set_same_size(&all, Axis::Width));
    assert!(close(&four.columns, &[0.25, 0.25, 0.25, 0.25]));
}

fn edited(library: &Library, edit: impl FnOnce(&mut Value)) -> Result<Library, vyuha_core::Invalid> {
    let mut value = library.to_value();
    edit(&mut value);
    Library::from_value(value)
}

#[test]
fn the_library_on_disk() {
    let mut library = Library::standard();
    let zones = library.layouts[0].zones.clone();
    library.layouts[0].set_same_size(&[zones[0], zones[2]], Axis::Width);
    assert_eq!(Library::from_slice(library.encoded().as_bytes()).as_ref(), Ok(&library), "constraints round trip");

    let old = edited(&library, |v| {
        for layout in v["layouts"].as_array_mut().unwrap() {
            layout.as_object_mut().unwrap().remove("constraints");
        }
    })
    .unwrap();
    assert!(old.layouts.len() == 3 && old.layouts[0].constraints.is_empty(), "a file without constraints loads");
    assert!(
        edited(&library, |v| v["layouts"][0]["constraints"] = json!([{"axis": "width", "a": {"start": 0, "length": 1}, "b": {"start": 5, "length": 1}}])).is_err(),
        "a constraint on a missing track is rejected"
    );

    let mut library = Library::standard();
    library.layouts[0].move_divider(Axis::Width, 0, 0.2);
    library.active_id = library.layouts[1].id.clone();
    let back = Library::from_slice(library.encoded().as_bytes()).unwrap();
    assert_eq!(back, library, "round trip");
    assert_eq!(back.active().name, "Wide Centre");
    assert!(edited(&library, |v| v["layouts"] = json!([])).is_err(), "no layouts is rejected");
    assert!(edited(&library, |v| { v["layouts"][0]["zones"].as_array_mut().unwrap().pop(); }).is_err(), "an uncovered cell is rejected");
    assert!(edited(&library, |v| v["layouts"][0]["columns"] = json!([0.5, 0.6, -0.1])).is_err(), "a negative track is rejected");
    assert!(Library::from_slice(b"not json").is_err(), "garbage is rejected");

    let mut orphan = library.clone();
    orphan.active_id = new_id();
    assert_eq!(orphan.active(), &library.layouts[0], "an unknown active id falls back to the first layout");
    assert_eq!(Library::from_slice(orphan.encoded().as_bytes()).unwrap().active_id, library.layouts[0].id, "and is repaired on load");

    // What this version does not know is kept, and identifiers are read in upper case.
    let kept = edited(&library, |v| {
        v["later"] = json!({"x": 1});
        v["layouts"][0]["hue"] = json!(7);
        let id = v["layouts"][1]["id"].as_str().unwrap().to_lowercase();
        v["layouts"][1]["id"] = json!(id.clone());
        v["activeID"] = json!(id);
    })
    .unwrap();
    assert_eq!(kept.to_value()["later"], json!({"x": 1}));
    assert_eq!(kept.to_value()["layouts"][0]["hue"], json!(7));
    assert_eq!(kept.active_id, library.layouts[1].id);
}

#[test]
fn suggestions_and_displays() {
    for (w, h) in [(3072.0, 1280.0), (5120.0, 1440.0), (1512.0, 982.0), (2560.0, 1440.0), (1440.0, 2560.0)] {
        let found = Layout::recommended(w, h);
        assert!(!found.is_empty() && found.iter().all(Layout::is_valid), "suggestions for {w} × {h} are valid");
    }
    assert_eq!(Layout::recommended(3072.0, 1280.0)[0].name, "Wide Centre");
    assert_eq!(Layout::recommended(5120.0, 1440.0)[0].columns.len(), 4);
    assert_eq!(Layout::recommended(1512.0, 982.0)[0].name, "Halves");
    assert!(Layout::recommended(1440.0, 2560.0).iter().all(|l| l.columns.len() == 1), "portrait gets rows");

    let mut renamed = Layout::grid("Mine", 3, 2);
    assert!(renamed.same_arrangement(&Layout::presets()[0]), "the same grid under another name");
    renamed.move_divider(Axis::Width, 0, 0.4);
    assert!(!renamed.same_arrangement(&Layout::presets()[0]), "but not once a divider moves");

    let mut library = Library::standard();
    let (a, b, c) = (library.layouts[0].clone(), library.layouts[1].clone(), library.layouts[2].clone());
    assert!(library.layout_for("x", None).is_none(), "a display given no layout has none");
    library.assign(&b.id, "x", None);
    library.assign(&c.id, "y", None);
    assert!(library.layout_for("x", None) == Some(&b) && library.layout_for("y", None) == Some(&c));
    assert!(library.layout_for("new", None).is_none(), "a new display does not take another's choice");
    library.assign(&b.id, "y", None);
    assert!(library.layout_for("y", None) == Some(&b), "one layout serves several displays");
    library.unassign("y", None);
    assert!(library.layout_for("y", None).is_none() && library.layout_for("x", None) == Some(&b));
    library.assign(&new_id(), "x", None);
    assert!(library.layout_for("x", None) == Some(&b), "an unknown layout is not assigned");
    assert_eq!(Library::from_slice(library.encoded().as_bytes()).unwrap(), library, "assignments survive a round trip");

    assert_eq!(library.remove(&b.id), Some(c.id.clone()), "removing returns the next layout");
    assert!(!library.assignments.contains_key("x") && library.layout_for("x", None).is_none(), "its display is left unassigned");
    library.remove(&a.id);
    assert!(library.remove(&c.id).is_none() && library.layouts.len() == 1, "the last layout stays");

    let standard = Library::standard();
    let upgraded = edited(&standard, |v| { v.as_object_mut().unwrap().remove("assignments"); v.as_object_mut().unwrap().remove("monitors"); }).unwrap();
    assert!(upgraded.assignments.is_empty() && upgraded.layouts.len() == 3, "an older file still loads");
    assert!(standard.to_value()["layouts"][0].get("mirrorColumns").is_none(), "the switches are no longer written");
    let converted = edited(&standard, |v| {
        v["layouts"][0]["mirrorColumns"] = json!(true);
        v["layouts"][0]["mirrorRows"] = json!(false);
    })
    .unwrap();
    assert_eq!(converted.layouts[0].constraints, vec![SizeConstraint { axis: Axis::Width, a: Span { start: 0, length: 1 }, b: Span { start: 2, length: 1 } }]);
    assert!(converted.to_value()["layouts"][0].get("mirrorRows").is_none());
    let mut wide_old = Layout::new("Wide Centre", &[1.0, 2.0, 1.0], &[1.0, 1.0], None);
    wide_old.merge((1, 0), (1, 1));
    assert!(!wide_old.same_arrangement(&Layout::presets()[1]), "constraints are part of the arrangement");
    assert!(edited(&standard, |v| v["assignments"] = json!({"x": new_id()})).unwrap().assignments.is_empty(), "an assignment to a missing layout is dropped on load");
}

#[test]
fn merging_libraries() {
    let base = Library::standard();
    let (a, b, c) = (base.layouts[0].clone(), base.layouts[1].clone(), base.layouts[2].clone());
    assert_eq!(Library::merged(Some(&base), &base, &base), base, "nothing changed, nothing changes");

    let (mut local, mut remote) = (base.clone(), base.clone());
    local.layouts[0].name = "Mine".into();
    remote.layouts[1].name = "Theirs".into();
    assert_eq!(names(&Library::merged(Some(&base), &local, &remote)), ["Mine", "Theirs", c.name.as_str()], "changes on both sides");
    remote.layouts[0].name = "Other".into();
    assert_eq!(Library::merged(Some(&base), &local, &remote).layouts[0].name, "Mine", "a clash goes to this computer");

    let (mut local, mut remote) = (base.clone(), base.clone());
    local.layouts.push(Layout::grid("L", 2, 2));
    remote.layouts.push(Layout::grid("R", 5, 1));
    assert_eq!(names(&Library::merged(Some(&base), &local, &remote)), [a.name.as_str(), b.name.as_str(), c.name.as_str(), "L", "R"]);

    let (mut local, mut remote) = (base.clone(), base.clone());
    remote.remove(&b.id);
    assert!(Library::merged(Some(&base), &local, &remote).layout(&b.id).is_none(), "a removal elsewhere is honoured");
    local.layouts[1].name = "Edited".into();
    assert!(names(&Library::merged(Some(&base), &local, &remote)).contains(&"Edited"), "unless it was edited here");
    let (mut local, mut remote) = (base.clone(), base.clone());
    local.remove(&b.id);
    assert!(Library::merged(Some(&base), &local, &remote).layout(&b.id).is_none(), "a removal here holds");
    remote.layouts[1].name = "Edited there".into();
    assert!(Library::merged(Some(&base), &local, &remote).layout(&b.id).is_none(), "even against an edit elsewhere");

    let (mut local, mut remote) = (base.clone(), base.clone());
    local.assign(&b.id, "here", None);
    remote.assign(&c.id, "there", None);
    let merged = Library::merged(Some(&base), &local, &remote);
    assert!(merged.assignments.len() == 2 && merged.assignments["here"] == b.id && merged.assignments["there"] == c.id && merged.active_id == b.id);
    remote.assign(&c.id, "here", None);
    assert_eq!(Library::merged(Some(&base), &local, &remote).assignments["here"], b.id, "this computer's choice for a display wins");
    let mut local = base.clone();
    local.assign(&b.id, "here", None);
    let agreed = local.clone();
    let mut remote = agreed.clone();
    remote.remove(&b.id);
    let merged = Library::merged(Some(&agreed), &local, &remote);
    assert!(!merged.assignments.contains_key("here") && merged.layout(&merged.active_id).is_some(), "no display is left pointing at nothing");

    // First time: two computers that both started with the standard layouts.
    let mut other = Library::standard();
    other.layouts.push(Layout::grid("Extra", 4, 1));
    let mut mine = base.clone();
    mine.assign(&b.id, "here", None);
    mine.layouts[2].name = "Halves, mine".into();
    let merged = Library::merged(None, &mine, &other);
    let mut found = names(&merged);
    found.sort();
    assert_eq!(found, ["Extra", "Grid 3 \u{d7} 2", "Halves", "Halves, mine", "Wide Centre"], "standard layouts are not doubled");
    assert!(merged.assignments["here"] == other.layouts[1].id && merged.active_id == other.layouts[1].id, "choices follow to the kept copy");
    assert_eq!(Library::from_slice(merged.encoded().as_bytes()).unwrap(), merged, "the result is a valid library");

    let mut library = base.clone();
    library.assign(&c.id, "uuid-1", Some("model:Dell@6144x2560"));
    assert_eq!(library.layout_for("uuid-2", Some("model:Dell@6144x2560")), Some(&c), "a model stands in for an unknown monitor");
    library.assign(&a.id, "uuid-9", None);
    assert!(library.layout_for("uuid-1", Some("model:Other")) == Some(&c) && library.layout_for("x", None).is_none());
    library.unassign("uuid-2", Some("model:Dell@6144x2560"));
    assert!(library.layout_for("uuid-2", Some("model:Dell@6144x2560")).is_none() && library.layout_for("uuid-1", Some("model:Dell@6144x2560")) == Some(&c));
}

#[test]
fn monitor_history() {
    let mut library = Library::standard();
    let (a, b) = (library.layouts[0].clone(), library.layouts[1].clone());
    let day0 = 800_000_000.0;
    let dell = seen("u1", "Dell", 3072.0, 1280.0, 2.0);
    assert!(library.see(&dell, Some("Desk"), day0), "a new monitor is recorded");
    assert_eq!(library.monitors["u1"].model(), "model:Dell@6144x2560");
    assert!(!library.see(&dell, Some("Desk"), day0 + 3600.0), "seen again soon after: nothing to write");
    assert!(library.see(&dell, Some("Desk"), day0 + 86_400.0));
    assert!(library.monitors["u1"].first_seen == day0 && library.monitors["u1"].last_seen == day0 + 86_400.0);
    assert!(library.see(&dell, Some("Laptop"), day0 + 86_500.0) && library.monitors["u1"].computer.as_deref() == Some("Laptop"));
    library.see(&seen("u2", "Built-in", 1512.0, 982.0, 2.0), None, day0);
    assert_eq!(library.history().iter().map(|m| m.id.as_str()).collect::<Vec<_>>(), ["u1", "u2"], "history runs latest first");

    library.assign(&b.id, "u1", None);
    library.see(&seen("u3", "Dell", 3072.0, 1280.0, 2.0), None, day0);
    assert!(library.layout_for("u3", None) == Some(&b) && library.layout_for("u2", None).is_none());
    let mut using: Vec<&str> = library.monitors_using(&b.id).iter().map(|m| m.id.as_str()).collect();
    using.sort();
    assert!(using == ["u1", "u3"] && library.monitors_using(&a.id).is_empty());
    assert_eq!(Library::from_slice(library.encoded().as_bytes()).unwrap(), library, "history survives a round trip");

    let mut other = Library::standard();
    other.layouts = library.layouts.clone();
    other.see(&dell, Some("Old"), day0 - 500.0);
    other.see(&seen("u9", "LG", 2560.0, 1440.0, 1.0), None, day0);
    let merged = Library::merged(Some(&library), &library, &other);
    assert_eq!(merged.monitors.keys().map(String::as_str).collect::<Vec<_>>(), ["u1", "u2", "u3", "u9"], "both histories are kept");
    assert!(merged.monitors["u1"].computer.as_deref() == Some("Laptop") && merged.monitors["u1"].first_seen == day0 - 500.0);

    let mut fresh = Library::standard();
    fresh.layouts = library.layouts.clone();
    fresh.see(&seen("u7", "Dell", 3072.0, 1280.0, 2.0), None, day0);
    fresh.see(&seen("u8", "Odd", 1000.0, 1000.0, 1.0), None, day0);
    fresh.assign(&a.id, "u7", None);
    fresh.assign(&a.id, "u8", None);
    let joined = Library::merged(None, &fresh, &library);
    assert_eq!(joined.layout_for("u7", None), Some(&b), "the account's layout for that model wins over the first pick");
    assert!(joined.layout_for("u8", None) == Some(&a) && joined.layout_for("u1", None) == Some(&b));
    assert_eq!(Library::merged(Some(&library), &other, &library).monitors, merged.monitors, "whichever side merges");
}

#[test]
fn a_new_install_gives_each_display_a_layout_that_suits_it() {
    let mut library = Library::standard();
    let displays = [seen("wide", "Dell", 3072.0, 1280.0, 2.0), seen("tall", "LG", 1440.0, 2560.0, 1.0)];
    assert!(library.note(&displays, Some("Desk"), 1.0, Adoption::Suggested));
    assert_eq!(library.layout_for("wide", None).unwrap().name, "Wide Centre");
    assert_eq!(library.layout_for("tall", None).unwrap().name, "Two Rows");
    assert_eq!(library.layouts.len(), 4, "a preset that suits is used, another is added");
    assert!(!library.note(&displays, Some("Desk"), 2.0, Adoption::None), "nothing more to note");

    let mut later = Library::standard();
    later.note(&[seen("new", "X", 1920.0, 1080.0, 1.0)], None, 1.0, Adoption::None);
    assert!(later.layout_for("new", None).is_none(), "a display connected later starts unassigned");
    let mut upgraded = Library::standard();
    upgraded.note(&[seen("old", "X", 1920.0, 1080.0, 1.0)], None, 1.0, Adoption::Active);
    assert_eq!(upgraded.layout_for("old", None).unwrap().id, upgraded.layouts[0].id);
}

#[test]
fn versions() {
    assert!(is_newer("0.10.0", "0.9.2"), "numbers, not text");
    assert!(is_newer("v0.6.1", "0.6.0") && is_newer("1.0", "v0.99.99"), "a leading v is ignored");
    assert!(!is_newer("0.6.0", "0.6.0") && !is_newer("0.6", "0.6.0"), "the same version is not newer");
    assert!(!is_newer("0.5.9", "0.6.0") && !is_newer("junk", "0.0.1"));
    assert!(is_newer("0.6.0.1", "0.6.0"), "a missing part counts as zero");
}
