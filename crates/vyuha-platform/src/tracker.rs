use crate::{Desktop, Input, Point, Rect};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Where a window dragged to a point would land: the screen's usable area,
/// the frame of each zone of that screen's layout, each zone's drop target,
/// and the zone whose target the point is on.
#[derive(Clone, Debug, PartialEq)]
pub struct Target {
    pub area: Rect,
    pub frames: Vec<Rect>,
    pub pads: Vec<Rect>,
    pub index: Option<usize>,
}

/// What the tracker needs from the app: the layout under a point, and
/// somewhere to draw it.
pub trait Sink: Send + 'static {
    /// `None` where the screen has no layout: windows move freely there.
    fn target(&mut self, point: Point) -> Option<Target>;
    fn show(&mut self, target: &Target);
    fn hide(&mut self);
}

enum State<W> {
    Idle,
    /// Button down, not yet moved far enough to look at anything.
    Armed { start: Point },
    /// Moved: watching the window under the cursor to see whether it follows.
    Watching { window: W, frame: Rect, since: Instant, last_check: Instant },
    Dragging { window: W },
    /// Not a window move, or cancelled with Esc: nothing until the button is released.
    Ignored,
}

/// Recognises a window being dragged by its title bar, shows the zones of
/// the screen it is over, and snaps it to the zone it is dropped on.
pub struct Tracker<D: Desktop, S: Sink> {
    desktop: Arc<D>,
    sink: S,
    state: State<D::Window>,
    pub enabled: bool,
}

const DRAG_THRESHOLD: f64 = 6.0;
const CHECK_INTERVAL: Duration = Duration::from_millis(30);
/// A window being moved follows the cursor at once. A drag that has not
/// moved its window in this long is something else (a selection, a slider).
const WATCH_LIMIT: Duration = Duration::from_millis(400);
/// After the mouse-up has reached the app, so its own drag has ended.
const DROP_DELAY: Duration = Duration::from_millis(30);

impl<D: Desktop, S: Sink> Tracker<D, S> {
    pub fn new(desktop: Arc<D>, sink: S) -> Self {
        Tracker { desktop, sink, state: State::Idle, enabled: true }
    }

    /// Feed it every input; returns true to swallow the event.
    pub fn handle(&mut self, input: Input) -> bool {
        self.handle_at(input, Instant::now())
    }

    pub fn handle_at(&mut self, input: Input, now: Instant) -> bool {
        match input {
            Input::Down(point) => {
                self.reset();
                if self.enabled {
                    self.state = State::Armed { start: point };
                }
            }
            Input::Moved(point) => self.moved(point, now),
            Input::Up(point) => {
                if let State::Dragging { window } = std::mem::replace(&mut self.state, State::Idle) {
                    self.drop_at(window, point);
                }
                self.reset();
            }
            Input::Cancelled => self.reset(),
            Input::Escape => {
                if matches!(self.state, State::Dragging { .. }) {
                    self.sink.hide();
                    self.state = State::Ignored;
                    return true;
                }
            }
        }
        false
    }

    /// Hides the zones and forgets the drag: for when input was interrupted.
    pub fn reset(&mut self) {
        self.sink.hide();
        self.state = State::Idle;
    }

    fn moved(&mut self, point: Point, now: Instant) {
        match std::mem::replace(&mut self.state, State::Ignored) {
            State::Armed { start } => {
                if (point.x - start.x).hypot(point.y - start.y) < DRAG_THRESHOLD {
                    self.state = State::Armed { start };
                    return;
                }
                let Some(window) = self.desktop.window_at(point) else { return };
                if self.desktop.is_own(&window) {
                    return;
                }
                let Some(frame) = self.desktop.frame(&window) else { return };
                self.state = State::Watching { window, frame, since: now, last_check: now };
            }
            State::Watching { window, frame, since, last_check } => {
                if now.duration_since(last_check) < CHECK_INTERVAL {
                    self.state = State::Watching { window, frame, since, last_check };
                    return;
                }
                let Some(current) = self.desktop.frame(&window) else { return };
                if current.width != frame.width || current.height != frame.height {
                    // being resized by an edge
                } else if current.x != frame.x || current.y != frame.y {
                    self.state = State::Dragging { window };
                    self.update(point);
                } else if now.duration_since(since) <= WATCH_LIMIT {
                    self.state = State::Watching { window, frame, since, last_check: now };
                }
            }
            State::Dragging { window } => {
                self.state = State::Dragging { window };
                self.update(point);
            }
            State::Idle => self.state = State::Idle,
            State::Ignored => {}
        }
    }

    fn update(&mut self, point: Point) {
        match self.sink.target(point) {
            Some(target) => self.sink.show(&target),
            None => self.sink.hide(),
        }
    }

    fn drop_at(&mut self, window: D::Window, point: Point) {
        let Some(target) = self.sink.target(point) else { return };
        let Some(frame) = target.index.and_then(|index| target.frames.get(index).copied()) else { return };
        let desktop = self.desktop.clone();
        std::thread::spawn(move || {
            std::thread::sleep(DROP_DELAY);
            desktop.set_frame(&window, frame);
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Handler, Screen};
    use std::sync::Mutex;

    #[derive(Default)]
    struct Fake {
        frame: Mutex<Option<Rect>>,
        own: bool,
        set: Mutex<Vec<Rect>>,
    }

    impl Desktop for Fake {
        type Window = u32;
        fn screens(&self) -> Vec<Screen> { Vec::new() }
        fn trusted(&self, _: bool) -> bool { true }
        fn watch(&self, _: Handler) -> Result<(), String> { Ok(()) }
        fn window_at(&self, _: Point) -> Option<u32> { self.frame.lock().unwrap().map(|_| 1) }
        fn is_own(&self, _: &u32) -> bool { self.own }
        fn frame(&self, _: &u32) -> Option<Rect> { *self.frame.lock().unwrap() }
        fn set_frame(&self, _: &u32, frame: Rect) { self.set.lock().unwrap().push(frame) }
    }

    #[derive(Clone, Default)]
    struct Log(Arc<Mutex<Vec<String>>>);

    struct Zones(Log);
    impl Sink for Zones {
        fn target(&mut self, point: Point) -> Option<Target> {
            let frame = Rect::new(0.0, 0.0, 500.0, 500.0);
            (point.x < 1000.0).then(|| Target { area: Rect::new(0.0, 0.0, 1000.0, 500.0), frames: vec![frame], pads: vec![frame.inset(125.0, 125.0)], index: (point.x < 500.0).then_some(0) })
        }
        fn show(&mut self, target: &Target) { self.0 .0.lock().unwrap().push(format!("show {:?}", target.index)) }
        fn hide(&mut self) { self.0 .0.lock().unwrap().push("hide".into()) }
    }

    fn at(x: f64) -> Point { Point { x, y: 10.0 } }

    fn drag(desktop: &Arc<Fake>, tracker: &mut Tracker<Fake, Zones>, to: f64) {
        let t0 = Instant::now();
        *desktop.frame.lock().unwrap() = Some(Rect::new(100.0, 100.0, 300.0, 200.0));
        tracker.handle_at(Input::Down(at(600.0)), t0);
        tracker.handle_at(Input::Moved(at(610.0)), t0);
        *desktop.frame.lock().unwrap() = Some(Rect::new(110.0, 100.0, 300.0, 200.0));
        tracker.handle_at(Input::Moved(at(to)), t0 + Duration::from_millis(40));
    }

    /// The frames the drop's thread sets: waited for up to a deadline, not
    /// a fixed time, as a busy CI runner can take longer than any guess.
    fn settled(desktop: &Fake) -> Vec<Rect> {
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            let set = desktop.set.lock().unwrap().clone();
            if !set.is_empty() || Instant::now() >= deadline {
                return set;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// The frames set once a drop's thread would have run: for a drop that
    /// sets none, which no deadline can prove.
    fn settle(desktop: &Fake) -> Vec<Rect> {
        std::thread::sleep(DROP_DELAY * 5);
        desktop.set.lock().unwrap().clone()
    }

    #[test]
    fn a_window_dropped_on_a_target_fills_its_zone() {
        let (desktop, log) = (Arc::new(Fake::default()), Log::default());
        let mut tracker = Tracker::new(desktop.clone(), Zones(log.clone()));
        drag(&desktop, &mut tracker, 300.0);
        assert_eq!(log.0.lock().unwrap().last().unwrap(), "show Some(0)");
        tracker.handle(Input::Up(at(300.0)));
        assert_eq!(settled(&desktop), vec![Rect::new(0.0, 0.0, 500.0, 500.0)]);
        assert_eq!(log.0.lock().unwrap().last().unwrap(), "hide");
    }

    #[test]
    fn dropped_off_a_target_or_after_escape_it_moves_as_usual() {
        let (desktop, log) = (Arc::new(Fake::default()), Log::default());
        let mut tracker = Tracker::new(desktop.clone(), Zones(log.clone()));
        drag(&desktop, &mut tracker, 700.0);
        assert_eq!(log.0.lock().unwrap().last().unwrap(), "show None");
        tracker.handle(Input::Up(at(700.0)));
        drag(&desktop, &mut tracker, 300.0);
        assert!(tracker.handle(Input::Escape), "Escape during a drag is swallowed");
        tracker.handle(Input::Moved(at(310.0)));
        tracker.handle(Input::Up(at(310.0)));
        assert!(settle(&desktop).is_empty());
        assert!(!tracker.handle(Input::Escape), "and passed on otherwise");
    }

    #[test]
    fn what_is_not_a_window_move_is_left_alone() {
        let (desktop, log) = (Arc::new(Fake::default()), Log::default());
        let mut tracker = Tracker::new(desktop.clone(), Zones(log.clone()));
        let t0 = Instant::now();
        // A resize: the size changes.
        *desktop.frame.lock().unwrap() = Some(Rect::new(100.0, 100.0, 300.0, 200.0));
        tracker.handle_at(Input::Down(at(600.0)), t0);
        tracker.handle_at(Input::Moved(at(610.0)), t0);
        *desktop.frame.lock().unwrap() = Some(Rect::new(100.0, 100.0, 320.0, 200.0));
        tracker.handle_at(Input::Moved(at(300.0)), t0 + Duration::from_millis(40));
        tracker.handle_at(Input::Up(at(300.0)), t0 + Duration::from_millis(50));
        // A drag inside a window that stays put (a selection).
        *desktop.frame.lock().unwrap() = Some(Rect::new(100.0, 100.0, 300.0, 200.0));
        tracker.handle_at(Input::Down(at(600.0)), t0);
        tracker.handle_at(Input::Moved(at(610.0)), t0);
        tracker.handle_at(Input::Moved(at(300.0)), t0 + Duration::from_millis(500));
        *desktop.frame.lock().unwrap() = Some(Rect::new(150.0, 100.0, 300.0, 200.0));
        tracker.handle_at(Input::Moved(at(300.0)), t0 + Duration::from_millis(600));
        tracker.handle_at(Input::Up(at(300.0)), t0 + Duration::from_millis(610));
        // Switched off.
        tracker.enabled = false;
        drag(&desktop, &mut tracker, 300.0);
        tracker.handle(Input::Up(at(300.0)));
        assert!(settle(&desktop).is_empty());
        assert!(log.0.lock().unwrap().iter().all(|line| line == "hide"));
    }
}
