//! Where a dragged window would land, and the zones drawn while it is
//! dragged: a click-through window over the screen's usable area.
use crate::{model, App};
use serde_json::json;
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
use vyuha_platform::{Point, Rect, Sink, Target};

pub struct Snap {
    app: App,
    shown: Option<Target>,
}

impl Snap {
    pub fn new(app: App) -> Snap {
        Snap { app, shown: None }
    }
}

impl Sink for Snap {
    fn target(&mut self, point: Point) -> Option<Target> {
        let screens = self.app.screens.lock().unwrap();
        let screen = screens.iter().find(|s| s.frame.contains(point))?;
        let area = screen.work;
        let store = self.app.store.lock().unwrap();
        // A display given no layout has no zones: windows move freely on it.
        // Zones held to a shape take their size from this screen's own shape.
        let layout = store.library.layout_for(&screen.id, Some(&model(screen)))?.fitted(area.width / area.height.max(1.0));
        Some(Target {
            area,
            frames: layout.zones.iter().map(|z| layout.frame(z, area)).collect(),
            pads: layout.zones.iter().map(|z| layout.pad(z, area)).collect(),
            index: layout.zone_index_at(point, area),
        })
    }

    fn show(&mut self, target: &Target) {
        if self.shown.as_ref() == Some(target) {
            return;
        }
        let Some(window) = self.app.handle.get_webview_window("overlay") else { return };
        let moved = self.shown.as_ref().map(|shown| shown.area) != Some(target.area);
        let area = target.area;
        // Each rectangle as fractions of the area, so the page needs no units.
        let unit = |r: &Rect| json!([(r.x - area.x) / area.width, (r.y - area.y) / area.height, r.width / area.width, r.height / area.height]);
        let _ = window.emit("zones", json!({ "frames": target.frames.iter().map(unit).collect::<Vec<_>>(), "pads": target.pads.iter().map(unit).collect::<Vec<_>>(), "index": target.index }));
        if moved {
            place(&window, area);
        }
        if self.shown.is_none() {
            order(&window, true);
        }
        self.shown = Some(target.clone());
    }

    fn hide(&mut self) {
        if self.shown.take().is_some() {
            if let Some(window) = self.app.handle.get_webview_window("overlay") {
                let _ = window.emit("zones", json!(null));
                order(&window, false);
            }
        }
    }
}

/// Desktop units are points on macOS and pixels elsewhere. The size goes
/// first: macOS resizes a window about its bottom-left corner, so a window
/// placed and then made taller would reach above the area (the first drag
/// drew every zone too high, while the overlay still had its initial size).
fn place(window: &WebviewWindow, area: Rect) {
    #[cfg(target_os = "macos")]
    {
        let _ = window.set_size(tauri::LogicalSize::new(area.width, area.height));
        let _ = window.set_position(tauri::LogicalPosition::new(area.x, area.y));
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = window.set_size(tauri::PhysicalSize::new(area.width as u32, area.height as u32));
        let _ = window.set_position(tauri::PhysicalPosition::new(area.x as i32, area.y as i32));
    }
}

/// Shows or hides the overlay without making this app the active one: the
/// app whose window is being dragged must keep the mouse.
#[cfg(target_os = "macos")]
fn order(window: &WebviewWindow, front: bool) {
    use objc2::msg_send;
    use objc2::runtime::AnyObject;
    let target = window.clone();
    let _ = window.run_on_main_thread(move || {
        let Ok(ns_window) = target.ns_window() else { return };
        let ns_window = ns_window as *mut AnyObject;
        unsafe {
            if front {
                let _: () = msg_send![ns_window, orderFrontRegardless];
            } else {
                let nobody: *mut AnyObject = std::ptr::null_mut();
                let _: () = msg_send![ns_window, orderOut: nobody];
            }
        }
    });
}

#[cfg(not(target_os = "macos"))]
fn order(window: &WebviewWindow, front: bool) {
    let _ = if front { window.show() } else { window.hide() };
}

pub fn create_overlay(handle: &AppHandle) -> tauri::Result<()> {
    let window = WebviewWindowBuilder::new(handle, "overlay", WebviewUrl::App("overlay.html".into()))
        .title("Vyuha zones")
        .transparent(true)
        .decorations(false)
        .shadow(false)
        .resizable(false)
        .always_on_top(true)
        .skip_taskbar(true)
        .focused(false)
        .focusable(false)
        .visible(false)
        .build()?;
    window.set_ignore_cursor_events(true)?;
    #[cfg(target_os = "macos")]
    {
        use objc2::msg_send;
        use objc2::runtime::AnyObject;
        let ns_window = window.ns_window()? as *mut AnyObject;
        // Above ordinary windows on every Space, also beside a full-screen
        // app; never in the window cycle.
        const STATUS_LEVEL: isize = 25;
        const BEHAVIOUR: usize = 1 | (1 << 4) | (1 << 6) | (1 << 8); // all Spaces, stationary, out of the cycle, with full screen
        unsafe {
            let _: () = msg_send![ns_window, setLevel: STATUS_LEVEL];
            let _: () = msg_send![ns_window, setCollectionBehavior: BEHAVIOUR];
        }
    }
    Ok(())
}
