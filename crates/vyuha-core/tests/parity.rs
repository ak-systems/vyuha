//! `fixtures/layout-parity.json` holds what the original (Swift) engine
//! answered to seeded random edits. This replays the same edits here; the
//! TypeScript engine in `ui/src/engine` replays the same file.
use serde_json::{json, Value};
use vyuha_core::{AspectConstraint, Axis, Constraint, Layout, SizeConstraint, Span, SplitDirection, Zone};

fn fixture() -> Value {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../fixtures/layout-parity.json");
    serde_json::from_slice(&std::fs::read(path).expect("the fixture")).expect("the fixture is JSON")
}

fn int(v: &Value) -> i64 {
    v.as_i64().unwrap_or_else(|| v.as_f64().expect("a number") as i64)
}
fn zone(v: &Value) -> Zone {
    Zone::new(int(&v[0]), int(&v[1]), int(&v[2]), int(&v[3]))
}
fn span(v: &Value) -> Span {
    Span { start: int(&v[0]), length: int(&v[1]) }
}
fn axis(v: &Value) -> Axis {
    if v == "width" { Axis::Width } else { Axis::Height }
}
fn floats(v: &Value) -> Vec<f64> {
    v.as_array().expect("a list").iter().map(|x| x.as_f64().expect("a number")).collect()
}
fn layout(snap: &Value) -> Layout {
    let mut l = Layout::grid(snap["name"].as_str().unwrap_or("s"), 1, 1);
    l.columns = floats(&snap["columns"]);
    l.rows = floats(&snap["rows"]);
    l.zones = snap["zones"].as_array().unwrap().iter().map(zone).collect();
    l.constraints = snap["constraints"].as_array().unwrap().iter().map(|c| SizeConstraint { axis: axis(&c[0]), a: span(&c[1]), b: span(&c[2]) }).collect();
    l.aspects = snap["aspects"].as_array().unwrap().iter().map(|a| AspectConstraint { zone: zone(&a[0]), ratio: a[1].as_f64().unwrap() }).collect();
    l.screen_aspect = snap["screenAspect"].as_f64().unwrap();
    l
}

fn z(zone: &Zone) -> Value {
    json!([zone.column, zone.row, zone.column_span, zone.row_span])
}
fn sp(s: &Span) -> Value {
    json!([s.start, s.length])
}
fn ax(a: Axis) -> &'static str {
    if a == Axis::Width { "width" } else { "height" }
}
fn con(c: &Constraint) -> Value {
    match c {
        Constraint::Size(s) => json!(["size", ax(s.axis), sp(&s.a), sp(&s.b)]),
        Constraint::Aspect(a) => json!(["aspect", z(&a.zone), a.ratio]),
    }
}
fn cons(list: &[Constraint]) -> Value {
    Value::Array(list.iter().map(con).collect())
}
fn groups(l: &Layout, a: Axis) -> Value {
    Value::Array(l.size_groups(a).iter().map(|g| Value::Array(g.iter().map(sp).collect())).collect())
}

/// Equal as JSON, with 1 and 1.0 the same number.
fn same_json(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => x.as_f64() == y.as_f64(),
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| same_json(p, q)),
        _ => a == b,
    }
}

fn same(l: &Layout, snap: &Value, place: &str) {
    let mine = json!({
        "zones": l.zones.iter().map(z).collect::<Vec<_>>(),
        "constraints": l.constraints.iter().map(|c| json!([ax(c.axis), sp(&c.a), sp(&c.b)])).collect::<Vec<_>>(),
        "aspects": l.aspects.iter().map(|a| json!([z(&a.zone), a.ratio])).collect::<Vec<_>>(),
        "screenAspect": l.screen_aspect, "valid": l.is_valid(), "unmet": cons(&l.unmet()),
        "groupsW": groups(l, Axis::Width), "groupsH": groups(l, Axis::Height),
    });
    for key in ["zones", "constraints", "aspects", "screenAspect", "valid", "unmet", "groupsW", "groupsH"] {
        assert!(same_json(&mine[key], &snap[key]), "{place}: {key} is {}, the original's {}", mine[key], snap[key]);
    }
    for (mine, theirs, what) in [(&l.columns, floats(&snap["columns"]), "column"), (&l.rows, floats(&snap["rows"]), "row")] {
        assert_eq!(mine.len(), theirs.len(), "{place}: {what} count");
        for (i, (a, b)) in mine.iter().zip(&theirs).enumerate() {
            assert!((a - b).abs() < 1e-12, "{place}: {what} {i} is {a}, the original's {b}");
        }
    }
}

#[test]
fn every_edit_gives_what_the_original_engine_gave() {
    let data = fixture();
    let mut steps = 0;
    for (index, case) in data["cases"].as_array().unwrap().iter().enumerate() {
        let mut l = layout(&data["starts"][index]);
        for (n, s) in case["steps"].as_array().unwrap().iter().enumerate() {
            let op = s["op"].as_str().unwrap();
            let place = format!("seed {} step {n} ({op})", case["seed"]);
            let group: Vec<Zone> = s["group"].as_array().map(|g| g.iter().map(zone).collect()).unwrap_or_default();
            let mut answers: Vec<(&str, Value)> = Vec::new();
            match op {
                "count" => l.set_track_count(axis(&s["axis"]), int(&s["n"])),
                "move" => l.move_divider(axis(&s["axis"]), int(&s["i"]), s["p"].as_f64().unwrap()),
                "merge" => l.merge((int(&s["a"][0]), int(&s["a"][1])), (int(&s["b"][0]), int(&s["b"][1]))),
                "cells" => l.split_into_cells(&zone(&s["zone"])),
                "free" => l.free(&group, axis(&s["axis"])),
                "fit" => answers.push(("ok", json!(l.fit(s["aspect"].as_f64().unwrap())))),
                "split" => {
                    let direction = if axis(&s["axis"]) == Axis::Width { SplitDirection::LeftAndRight } else { SplitDirection::TopAndBottom };
                    let target = zone(&s["zone"]);
                    answers.push(("can", json!(l.can_split(&target, direction))));
                    answers.push(("ok", json!(l.split(&target, direction))));
                }
                "same" => {
                    let a = axis(&s["axis"]);
                    answers.push(("can", json!(l.can_set_same_size(&group, a))));
                    answers.push(("obstacles", cons(&l.obstacles_to_same_size(&group, a))));
                    answers.push(("linked", Value::Array(l.linked(&group[0], a).iter().map(z).collect())));
                    answers.push(("ok", json!(l.set_same_size(&group, a))));
                }
                "aspect" => {
                    let ratio = s.get("ratio").and_then(Value::as_f64);
                    if let Some(ratio) = ratio {
                        answers.push(("can", json!(l.can_set_aspect(ratio, &group))));
                        answers.push(("obstacles", cons(&l.obstacles_to_aspect(ratio, &group))));
                    }
                    answers.push(("ok", json!(l.set_aspect(ratio, &group))));
                }
                other => panic!("unknown op {other}"),
            }
            for (key, mine) in answers {
                assert!(same_json(&mine, &s[key]), "{place}: {key} is {mine}, the original's {}", s[key]);
            }
            same(&l, &s["after"], &place);
            steps += 1;
        }
    }
    assert!(steps > 400, "only {steps} steps replayed");
}

#[test]
fn a_screen_is_suggested_what_the_original_suggested() {
    let data = fixture();
    for r in data["recommended"].as_array().unwrap() {
        let (width, height) = (r["width"].as_f64().unwrap(), r["height"].as_f64().unwrap());
        let mine = Layout::recommended(width, height);
        let theirs = r["layouts"].as_array().unwrap();
        assert_eq!(mine.iter().map(|l| l.name.as_str()).collect::<Vec<_>>(), theirs.iter().map(|l| l["name"].as_str().unwrap()).collect::<Vec<_>>());
        for (l, snap) in mine.iter().zip(theirs) {
            same(l, snap, &format!("{width}x{height} {}", l.name));
        }
    }
    let presets = Layout::presets();
    let theirs = data["presets"].as_array().unwrap();
    assert_eq!(presets.len(), theirs.len());
    for (l, snap) in presets.iter().zip(theirs) {
        assert_eq!(l.name, snap["name"].as_str().unwrap());
        same(l, snap, &format!("preset {}", l.name));
    }
}
