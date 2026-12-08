//! Vyuha's layout engine, with no window system in it: zones on a grid of
//! tracks, the constraints that hold them, the library of layouts a user
//! keeps, and how two copies of a library merge.
//!
//! `ui/src/engine` is the same engine in TypeScript, for the editor. Both
//! replay `fixtures/layout-parity.json`, so they answer every edit alike.

mod layout;
mod library;
mod merge;
mod solve;
mod version;

pub use layout::{
    AspectConstraint, Axis, Constraint, Layout, Point, Rect, SizeConstraint, Span, SplitDirection, Zone,
};
pub use library::{apple_seconds, model_name, Adoption, Invalid, Library, Monitor, Seen};
pub use version::is_newer;

/// A new identifier, written as the libraries on disk write theirs.
pub fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}
