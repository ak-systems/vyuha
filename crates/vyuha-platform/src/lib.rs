//! What Vyuha asks of a window system, and one implementation per system:
//! the screens, the left mouse button wherever it is pressed, and the frames
//! of other apps' windows. No user interface here: the app draws the zones.
//!
//! All positions are in *desktop units*, y-down from the top-left of the
//! primary screen: points on macOS, physical pixels on Windows and X11.
//! Whatever the system, a window's frame, a mouse position and a screen's
//! frame are in the same units, which is all the app relies on.

mod tracker;

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
pub use macos::System;

#[cfg(target_os = "windows")]
mod windows;
#[cfg(target_os = "windows")]
pub use windows::System;

#[cfg(all(unix, not(target_os = "macos")))]
mod linux;
#[cfg(all(unix, not(target_os = "macos")))]
pub use linux::System;

pub use tracker::{Sink, Target, Tracker};
pub use vyuha_core::{Point, Rect};

/// One connected screen.
#[derive(Clone, Debug, PartialEq)]
pub struct Screen {
    /// Stable for a monitor across restarts and re-plugging, as far as the
    /// system allows; what a layout is assigned to.
    pub id: String,
    /// The monitor's name as the system shows it.
    pub name: String,
    /// The whole screen, in desktop units.
    pub frame: Rect,
    /// The area windows may use (less menu bar, Dock, taskbar or panels), in
    /// desktop units.
    pub work: Rect,
    /// Physical pixels per point: 2 on a Retina display, 1.5 at 150 %.
    pub scale: f64,
    /// Desktop units per point: 1 on macOS, `scale` where desktop units are
    /// pixels. `frame.width / units_per_point` is the width in points.
    pub units_per_point: f64,
}

/// What the left mouse button and the Escape key are doing, anywhere on the
/// desktop.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Input {
    Down(Point),
    Moved(Point),
    Up(Point),
    /// Escape was pressed. Sent only while the handler last answered a
    /// `Down` or `Moved` (the button is held); the handler returns true to
    /// keep the key from the app under the cursor.
    Escape,
    /// The system stopped delivering input for a while: whatever drag was
    /// under way is over.
    Cancelled,
}

/// A handler returns true to swallow the event. Only honoured for `Escape`.
pub type Handler = Box<dyn FnMut(Input) -> bool + Send + 'static>;

/// A window system. `System::new()` gives the one this build is for.
///
/// Threads: on macOS `screens` and `watch` must be called on the main thread,
/// and the handler runs there. Elsewhere any thread will do, and the handler
/// runs on a thread of the implementation's own. The window calls
/// (`window_at`, `frame`, `set_frame`, `is_own`) may be made from any thread
/// and must not block for long: they are made while the mouse is moving.
pub trait Desktop: Send + Sync + 'static {
    /// Another app's top-level window.
    type Window: Clone + Send + 'static;

    /// The connected screens, the primary one first.
    fn screens(&self) -> Vec<Screen>;

    /// Whether the system lets this app watch the mouse and move windows
    /// (macOS's Accessibility permission; always true elsewhere). With
    /// `prompt`, the system asks the user if it has not yet.
    fn trusted(&self, prompt: bool) -> bool;

    /// Starts delivering input to `handler`, until the process ends. Fails
    /// without the permission, or where the system offers no way to (a
    /// Wayland session): the message is for the user.
    fn watch(&self, handler: Handler) -> Result<(), String>;

    /// The top-level window under a point, whoever owns it.
    fn window_at(&self, point: Point) -> Option<Self::Window>;

    /// True for one of this app's own windows.
    fn is_own(&self, window: &Self::Window) -> bool;

    /// The window's frame as the user sees it (without invisible resize
    /// borders or shadows).
    fn frame(&self, window: &Self::Window) -> Option<Rect>;

    /// Moves and resizes the window so that what the user sees fills `frame`.
    fn set_frame(&self, window: &Self::Window, frame: Rect);
}
