//! X11: RandR for the screens, XInput 2 raw events for the mouse, and EWMH
//! (with ICCCM underneath) for other apps' windows. Desktop units are
//! physical pixels in root-window coordinates.
//!
//! A Wayland session offers no way to see or move another app's windows, so
//! `watch` refuses there, XWayland or not.

use crate::{Desktop, Handler, Input, Point, Rect, Screen};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use x11rb::connection::Connection;
use x11rb::protocol::randr::{self, ConnectionExt as _};
use x11rb::protocol::xinput::{self, ConnectionExt as _};
use x11rb::protocol::xproto::{
    self, AtomEnum, ClientMessageEvent, ConfigureWindowAux, ConnectionExt as _, GetGeometryReply, GetPropertyReply,
    KeyButMask, MapState, WindowClass,
};
use x11rb::protocol::Event;
use x11rb::rust_connection::RustConnection;

x11rb::atom_manager! {
    Atoms: AtomsCookie {
        WM_STATE,
        RESOURCE_MANAGER,
        EDID,
        _NET_SUPPORTED,
        _NET_CURRENT_DESKTOP,
        _NET_WORKAREA,
        _NET_WM_PID,
        _NET_FRAME_EXTENTS,
        _GTK_FRAME_EXTENTS,
        _NET_MOVERESIZE_WINDOW,
        _NET_WM_STATE,
        _NET_WM_STATE_MAXIMIZED_VERT,
        _NET_WM_STATE_MAXIMIZED_HORZ,
        _NET_WM_STATE_FULLSCREEN,
        _NET_WM_WINDOW_TYPE,
        _NET_WM_WINDOW_TYPE_DESKTOP,
        _NET_WM_WINDOW_TYPE_DOCK,
        _NET_WM_WINDOW_TYPE_MENU,
        _NET_WM_WINDOW_TYPE_TOOLTIP,
        _NET_WM_WINDOW_TYPE_NOTIFICATION,
        _NET_WM_WINDOW_TYPE_DND,
        _NET_WM_WINDOW_TYPE_POPUP_MENU,
        _NET_WM_WINDOW_TYPE_DROPDOWN_MENU,
        _NET_WM_WINDOW_TYPE_COMBO,
        _NET_WM_WINDOW_TYPE_SPLASH,
    }
}

/// Another app's top-level window: the *client* window (the one the app
/// created and the window manager put `WM_STATE` on), not the frame the
/// window manager wrapped around it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Window(xproto::Window);

const WAYLAND: &str = "Vyuha cannot move other apps' windows in a Wayland session. Log in to an X11 session to use it.";

const XI_ALL_MASTER_DEVICES: xinput::DeviceId = 1;
const XK_ESCAPE: u32 = 0xff1b;
const STATIC_GRAVITY: u32 = 10;
/// `_NET_WM_STATE` and `_NET_MOVERESIZE_WINDOW` source indication 2: a
/// direct user action (a pager), which window managers do not second-guess.
const SOURCE_USER: u32 = 2;
/// How long a window manager and a client-side-decorated app get to finish
/// leaving the maximised or fullscreen state before the frame is set.
const UNMAXIMISE_SETTLE: Duration = Duration::from_millis(100);
/// Top-level windows under the point looked into before giving up, how deep
/// a client is looked for below a frame, and how many windows per level.
const CANDIDATES: usize = 8;
const CLIENT_DEPTH: usize = 4;
const CLIENT_BREADTH: usize = 64;

struct Conn {
    conn: RustConnection,
    root: xproto::Window,
    atoms: Atoms,
}

/// The X11 desktop. One connection for the calls, made on first use, and
/// one of its own for the input thread.
pub struct System {
    conn: Mutex<Option<Arc<Conn>>>,
    watching: AtomicBool,
}

impl Default for System {
    fn default() -> Self {
        System::new()
    }
}

impl System {
    pub fn new() -> System {
        System { conn: Mutex::new(None), watching: AtomicBool::new(false) }
    }

    /// The shared connection, made on first use; tried again on every call
    /// until it succeeds. `RustConnection` is itself thread-safe, so calls
    /// from several threads share it without holding the lock.
    fn conn(&self) -> Option<Arc<Conn>> {
        let mut slot = self.conn.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if slot.is_none() {
            *slot = Conn::open().ok().map(Arc::new);
        }
        slot.clone()
    }
}

#[derive(Clone, Copy, Default)]
struct Extents {
    left: f64,
    right: f64,
    top: f64,
    bottom: f64,
}

impl Extents {
    /// `_NET_FRAME_EXTENTS` and `_GTK_FRAME_EXTENTS` are both left, right,
    /// top, bottom.
    fn from(values: &[u32]) -> Extents {
        match values {
            [left, right, top, bottom, ..] => {
                Extents { left: *left as f64, right: *right as f64, top: *top as f64, bottom: *bottom as f64 }
            }
            _ => Extents::default(),
        }
    }
}

/// Where a client window is, and what surrounds it.
struct Placement {
    /// The client window with its X border, in root coordinates.
    outer: Rect,
    border: f64,
    /// The decorations the window manager draws around the client.
    net: Extents,
    /// The invisible shadow margin a client-side-decorated window draws
    /// inside its own window.
    gtk: Extents,
}

impl Placement {
    /// What the user sees: the client, plus the window manager's
    /// decorations, less the client's own invisible margins.
    fn visible(&self) -> Rect {
        let framed = Rect::new(
            self.outer.x - self.net.left,
            self.outer.y - self.net.top,
            self.outer.width + self.net.left + self.net.right,
            self.outer.height + self.net.top + self.net.bottom,
        );
        let shown = Rect::new(
            framed.x + self.gtk.left,
            framed.y + self.gtk.top,
            framed.width - self.gtk.left - self.gtk.right,
            framed.height - self.gtk.top - self.gtk.bottom,
        );
        if shown.width > 0.0 && shown.height > 0.0 {
            shown
        } else {
            framed
        }
    }
}

fn values32(reply: &GetPropertyReply) -> Vec<u32> {
    reply.value32().map(|values| values.collect()).unwrap_or_default()
}

/// A window's rectangle in its parent, X border included.
fn outer_in_parent(geometry: &GetGeometryReply) -> Rect {
    let border = 2.0 * geometry.border_width as f64;
    Rect::new(geometry.x as f64, geometry.y as f64, geometry.width as f64 + border, geometry.height as f64 + border)
}

impl Conn {
    fn open() -> Result<Conn, String> {
        let (conn, screen) = RustConnection::connect(None).map_err(|error| error.to_string())?;
        let root = conn.setup().roots.get(screen).map(|screen| screen.root).ok_or("no such X screen")?;
        let atoms = Atoms::new(&conn)
            .map_err(|error| error.to_string())?
            .reply()
            .map_err(|error| error.to_string())?;
        Ok(Conn { conn, root, atoms })
    }

    /// A 32-bit property's values; empty when it is missing or unreadable.
    fn property32(&self, window: xproto::Window, property: xproto::Atom, kind: AtomEnum) -> Vec<u32> {
        self.conn
            .get_property(false, window, property, kind, 0, 4096)
            .ok()
            .and_then(|cookie| cookie.reply().ok())
            .map(|reply| values32(&reply))
            .unwrap_or_default()
    }

    /// Four requests sent together, one wait.
    fn placement(&self, window: xproto::Window) -> Option<Placement> {
        let geometry = self.conn.get_geometry(window).ok()?;
        let origin = self.conn.translate_coordinates(window, self.root, 0, 0).ok()?;
        let net = self.conn.get_property(false, window, self.atoms._NET_FRAME_EXTENTS, AtomEnum::CARDINAL, 0, 4).ok()?;
        let gtk = self.conn.get_property(false, window, self.atoms._GTK_FRAME_EXTENTS, AtomEnum::CARDINAL, 0, 4).ok()?;
        let geometry = geometry.reply().ok()?;
        let origin = origin.reply().ok()?;
        let net = net.reply().map(|reply| Extents::from(&values32(&reply))).unwrap_or_default();
        let gtk = gtk.reply().map(|reply| Extents::from(&values32(&reply))).unwrap_or_default();
        if !origin.same_screen {
            return None;
        }
        // The translated origin is inside the border; the border is part of
        // what is on screen (non-reparenting window managers draw one).
        let border = geometry.border_width as f64;
        let outer = Rect::new(
            origin.dst_x as f64 - border,
            origin.dst_y as f64 - border,
            geometry.width as f64 + 2.0 * border,
            geometry.height as f64 + 2.0 * border,
        );
        Some(Placement { outer, border, net, gtk })
    }

    /// The window with `WM_STATE` at or below a top-level window: the
    /// client, wherever the window manager put it inside its frame. Not
    /// limited to windows under the pointer: over a title bar the pointer is
    /// in the frame and outside the client. Two waits per level.
    fn client_of(&self, top: xproto::Window) -> Option<xproto::Window> {
        let mut level = vec![top];
        for _ in 0..CLIENT_DEPTH {
            let states: Vec<_> = level
                .iter()
                .map(|&window| (window, self.conn.get_property(false, window, self.atoms.WM_STATE, AtomEnum::ANY, 0, 0)))
                .collect();
            let trees: Vec<_> = level.iter().map(|&window| self.conn.query_tree(window)).collect();
            let mut found = None;
            for (window, cookie) in states {
                let has = cookie.ok().and_then(|cookie| cookie.reply().ok()).is_some_and(|reply| reply.type_ != 0);
                if has && found.is_none() {
                    found = Some(window);
                }
            }
            if found.is_some() {
                return found;
            }
            let mut next = Vec::new();
            for cookie in trees {
                if let Some(tree) = cookie.ok().and_then(|cookie| cookie.reply().ok()) {
                    // Children come bottom to top; look at the top ones first.
                    next.extend(tree.children.into_iter().rev());
                }
            }
            next.truncate(CLIENT_BREADTH);
            if next.is_empty() {
                return None;
            }
            level = next;
        }
        None
    }

    /// True for the kinds of window that are not an app's main window.
    fn is_fixture(&self, window: xproto::Window) -> bool {
        let atoms = &self.atoms;
        let fixtures = [
            atoms._NET_WM_WINDOW_TYPE_DESKTOP,
            atoms._NET_WM_WINDOW_TYPE_DOCK,
            atoms._NET_WM_WINDOW_TYPE_MENU,
            atoms._NET_WM_WINDOW_TYPE_TOOLTIP,
            atoms._NET_WM_WINDOW_TYPE_NOTIFICATION,
            atoms._NET_WM_WINDOW_TYPE_DND,
            atoms._NET_WM_WINDOW_TYPE_POPUP_MENU,
            atoms._NET_WM_WINDOW_TYPE_DROPDOWN_MENU,
            atoms._NET_WM_WINDOW_TYPE_COMBO,
            atoms._NET_WM_WINDOW_TYPE_SPLASH,
        ];
        self.property32(window, atoms._NET_WM_WINDOW_TYPE, AtomEnum::ATOM).iter().any(|kind| fixtures.contains(kind))
    }

    /// The viewable InputOutput children of the root under a point, topmost
    /// first. One wait for the tree, one for every child's attributes and
    /// geometry, sent together.
    fn tops_at(&self, point: Point) -> Vec<xproto::Window> {
        let Some(tree) = self.conn.query_tree(self.root).ok().and_then(|cookie| cookie.reply().ok()) else {
            return Vec::new();
        };
        let asked: Vec<_> = tree
            .children
            .iter()
            .rev()
            .map(|&window| (window, self.conn.get_window_attributes(window), self.conn.get_geometry(window)))
            .collect();
        let mut tops = Vec::new();
        for (window, attributes, geometry) in asked {
            let attributes = attributes.ok().and_then(|cookie| cookie.reply().ok());
            let geometry = geometry.ok().and_then(|cookie| cookie.reply().ok());
            let (Some(attributes), Some(geometry)) = (attributes, geometry) else { continue };
            if attributes.class == WindowClass::INPUT_OUTPUT
                && attributes.map_state == MapState::VIEWABLE
                && outer_in_parent(&geometry).contains(point)
            {
                tops.push(window);
            }
        }
        tops
    }

    fn window_at(&self, point: Point) -> Option<xproto::Window> {
        // The X stacking order, not `_NET_CLIENT_LIST_STACKING`: the tree is
        // what is really on screen, on every window manager. The client list
        // also holds windows on other desktops, which some window managers
        // (KWin, for its thumbnails) keep mapped, and `_NET_WM_DESKTOP`
        // cannot rule them out where each monitor shows its own desktop (i3).
        for top in self.tops_at(point).into_iter().take(CANDIDATES) {
            // No client: an override-redirect window (a menu, a tooltip, a
            // compositor's helper). Look below it rather than give up; a
            // wrong pick is harmless, because the tracker only acts on a
            // window that follows the mouse.
            let Some(client) = self.client_of(top) else { continue };
            if self.is_fixture(client) {
                return None;
            }
            // Over the invisible shadow of a client-side-decorated window
            // the pointer is on whatever shows through it.
            if self.placement(client).is_some_and(|placement| placement.visible().contains(point)) {
                return Some(client);
            }
        }
        None
    }

    /// Asks the window manager to drop up to two `_NET_WM_STATE` states.
    fn remove_state(&self, window: xproto::Window, first: xproto::Atom, second: xproto::Atom) {
        const REMOVE: u32 = 0;
        self.send_to_root(window, self.atoms._NET_WM_STATE, [REMOVE, first, second, SOURCE_USER, 0]);
    }

    /// A client message to the root window, which is how EWMH requests reach
    /// the window manager.
    fn send_to_root(&self, window: xproto::Window, kind: xproto::Atom, data: [u32; 5]) {
        let event = ClientMessageEvent::new(32, window, kind, data);
        let mask = xproto::EventMask::SUBSTRUCTURE_REDIRECT | xproto::EventMask::SUBSTRUCTURE_NOTIFY;
        let _ = self.conn.send_event(false, self.root, mask, event);
    }

    fn set_frame(&self, window: xproto::Window, frame: Rect) {
        let atoms = &self.atoms;
        // A maximised or fullscreen window does not move. Only what is set
        // is cleared: an unneeded request can still start an animation.
        let states = self.property32(window, atoms._NET_WM_STATE, AtomEnum::ATOM);
        let has = |state: xproto::Atom| states.contains(&state);
        let mut cleared = false;
        if has(atoms._NET_WM_STATE_MAXIMIZED_VERT) || has(atoms._NET_WM_STATE_MAXIMIZED_HORZ) {
            self.remove_state(window, atoms._NET_WM_STATE_MAXIMIZED_VERT, atoms._NET_WM_STATE_MAXIMIZED_HORZ);
            cleared = true;
        }
        if has(atoms._NET_WM_STATE_FULLSCREEN) {
            self.remove_state(window, atoms._NET_WM_STATE_FULLSCREEN, 0);
            cleared = true;
        }
        if cleared {
            // Decorations and shadow margins come back with the normal
            // state, the margins set by the app itself some time after. The
            // extents read below must be the normal state's. (This runs on
            // the tracker's drop thread, not while the mouse moves.)
            let _ = self.conn.flush();
            std::thread::sleep(UNMAXIMISE_SETTLE);
        }
        let Some(now) = self.placement(window) else { return };

        // The inverse of `Placement::visible`: the client window (with its
        // X border) that makes the visible frame fill `frame`. Inside the
        // window manager's decorations, and larger by the client's own
        // invisible margins.
        let (net, gtk) = (now.net, now.gtk);
        let x = (frame.x + net.left - gtk.left).round();
        let y = (frame.y + net.top - gtk.top).round();
        let width = (frame.width - net.left - net.right + gtk.left + gtk.right - 2.0 * now.border).round().max(1.0);
        let height = (frame.height - net.top - net.bottom + gtk.top + gtk.bottom - 2.0 * now.border).round().max(1.0);

        if self.property32(self.root, atoms._NET_SUPPORTED, AtomEnum::ATOM).contains(&atoms._NET_MOVERESIZE_WINDOW) {
            // StaticGravity, and the *client* rectangle. A move-resize
            // request's width and height are the client's in every gravity;
            // only the meaning of x and y changes. Under StaticGravity they
            // are where the client window itself goes, so the whole request
            // is one rectangle with one meaning, whatever the window's own
            // gravity is and however the window manager counts its
            // decorations (with NorthWestGravity, x and y would be the
            // frame's corner for a decorated window but the shadow's corner
            // for a client-side-decorated one). Bits 8 to 11 say x, y,
            // width and height are all given; bits 12 to 15 are the source.
            let flags = STATIC_GRAVITY | 0xf << 8 | SOURCE_USER << 12;
            let data = [flags, x as i32 as u32, y as i32 as u32, width as u32, height as u32];
            self.send_to_root(window, atoms._NET_MOVERESIZE_WINDOW, data);
        } else {
            // No EWMH window manager. A plain ConfigureWindow goes straight
            // to an unmanaged window, and to a window manager as a
            // ConfigureRequest that places the window by its own gravity:
            // NorthWest unless the app said otherwise, where x and y are the
            // outer corner of the frame.
            let aux = ConfigureWindowAux::new()
                .x((x - net.left) as i32)
                .y((y - net.top) as i32)
                .width(width as u32)
                .height(height as u32);
            let _ = self.conn.configure_window(window, &aux);
        }
        let _ = self.conn.flush();
    }

    fn screens(&self) -> Vec<Screen> {
        let scale = self.scale();
        let work = self.work_area();
        let mut screens: Vec<Screen> = Vec::new();
        for monitor in self.monitors() {
            let name = self.atom_name(monitor.name).unwrap_or_default();
            let edid = monitor.outputs.first().and_then(|&output| self.edid(output));
            let frame = Rect::new(monitor.x as f64, monitor.y as f64, monitor.width as f64, monitor.height as f64);
            // Two monitors of one model whose EDIDs carry no serial number
            // get the same id from the EDID: tell the later ones apart by
            // where they are plugged in.
            let mut id = edid.as_ref().map(|edid| edid.id.clone()).unwrap_or_else(|| name.clone());
            if screens.iter().any(|screen| screen.id == id) {
                id = format!("{id}/{name}");
            }
            let screen = Screen {
                id,
                name: edid.and_then(|edid| edid.name).unwrap_or(name),
                frame,
                work: work.and_then(|work| intersection(frame, work)).unwrap_or(frame),
                scale,
                units_per_point: scale,
            };
            if monitor.primary {
                screens.insert(0, screen);
            } else {
                screens.push(screen);
            }
        }
        if screens.is_empty() {
            // No RandR 1.5, or no monitor: the root window is the screen.
            if let Some(root) = self.conn.get_geometry(self.root).ok().and_then(|cookie| cookie.reply().ok()) {
                let frame = Rect::new(0.0, 0.0, root.width as f64, root.height as f64);
                screens.push(Screen {
                    id: "root".into(),
                    name: "Screen".into(),
                    frame,
                    work: work.and_then(|work| intersection(frame, work)).unwrap_or(frame),
                    scale,
                    units_per_point: scale,
                });
            }
        }
        screens
    }

    fn monitors(&self) -> Vec<randr::MonitorInfo> {
        let version = self.conn.randr_query_version(1, 5).ok().and_then(|cookie| cookie.reply().ok());
        if !version.is_some_and(|version| (version.major_version, version.minor_version) >= (1, 5)) {
            return Vec::new();
        }
        self.conn
            .randr_get_monitors(self.root, true)
            .ok()
            .and_then(|cookie| cookie.reply().ok())
            .map(|reply| reply.monitors)
            .unwrap_or_default()
    }

    fn atom_name(&self, atom: xproto::Atom) -> Option<String> {
        let reply = self.conn.get_atom_name(atom).ok()?.reply().ok()?;
        Some(String::from_utf8_lossy(&reply.name).into_owned())
    }

    fn edid(&self, output: randr::Output) -> Option<Edid> {
        // Length is in 4-byte units: the base block and three extensions.
        let reply = self
            .conn
            .randr_get_output_property(output, self.atoms.EDID, AtomEnum::ANY, 0, 128, false, false)
            .ok()?
            .reply()
            .ok()?;
        (reply.format == 8).then(|| Edid::parse(&reply.data)).flatten()
    }

    /// The current desktop's `_NET_WORKAREA`: one rectangle for the whole
    /// desktop, all monitors together.
    fn work_area(&self) -> Option<Rect> {
        let areas = self.property32(self.root, self.atoms._NET_WORKAREA, AtomEnum::CARDINAL);
        let desktop = self.property32(self.root, self.atoms._NET_CURRENT_DESKTOP, AtomEnum::CARDINAL);
        let index = desktop.first().copied().unwrap_or(0) as usize;
        let at = index.saturating_mul(4);
        let area = areas.get(at..at.saturating_add(4)).or_else(|| areas.get(..4))?;
        // x and y are CARDINALs holding signed values.
        Some(Rect::new(area[0] as i32 as f64, area[1] as i32 as f64, area[2] as f64, area[3] as f64))
    }

    /// `Xft.dpi` from the resource database over 96, which is what GTK, Qt
    /// and the desktops' scaling settings go by. 1 when it is not set.
    fn scale(&self) -> f64 {
        self.conn
            .get_property(false, self.root, self.atoms.RESOURCE_MANAGER, AtomEnum::STRING, 0, 1 << 18)
            .ok()
            .and_then(|cookie| cookie.reply().ok())
            .and_then(|reply| xft_dpi(&String::from_utf8_lossy(&reply.value)))
            .map(|dpi| dpi / 96.0)
            .unwrap_or(1.0)
    }
}

fn xft_dpi(resources: &str) -> Option<f64> {
    let dpi = resources
        .lines()
        .filter_map(|line| line.trim().strip_prefix("Xft.dpi:"))
        .filter_map(|value| value.trim().parse::<f64>().ok())
        .next_back()?;
    (dpi.is_finite() && (24.0..=960.0).contains(&dpi)).then_some(dpi)
}

fn intersection(a: Rect, b: Rect) -> Option<Rect> {
    let (x, y) = (a.x.max(b.x), a.y.max(b.y));
    let (right, bottom) = (a.right().min(b.right()), a.bottom().min(b.bottom()));
    (right > x && bottom > y).then(|| Rect::new(x, y, right - x, bottom - y))
}

struct Edid {
    /// Manufacturer, product code and serial number: the same wherever the
    /// monitor is plugged in.
    id: String,
    /// The product name descriptor, when there is one.
    name: Option<String>,
}

impl Edid {
    fn parse(data: &[u8]) -> Option<Edid> {
        const HEADER: [u8; 8] = [0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0];
        let block = data.get(..128)?;
        if block[..8] != HEADER {
            return None;
        }
        // Three letters, five bits each ('A' is 1), big-endian.
        let packed = u16::from_be_bytes([block[8], block[9]]);
        let maker: String = [packed >> 10, packed >> 5, packed]
            .iter()
            .map(|bits| match (bits & 0x1f) as u8 {
                letter @ 1..=26 => (b'A' + letter - 1) as char,
                _ => '?',
            })
            .collect();
        let product = u16::from_le_bytes([block[10], block[11]]);
        let serial = u32::from_le_bytes([block[12], block[13], block[14], block[15]]);
        // Four 18-byte descriptors; a display descriptor starts with three
        // zero bytes, then its tag: 0xFC is the product name, 13 bytes of
        // text ended by a line feed.
        let name = [54, 72, 90, 108]
            .iter()
            .map(|&at| &block[at..at + 18])
            .find(|descriptor| descriptor[..3] == [0, 0, 0] && descriptor[3] == 0xfc)
            .map(|descriptor| {
                let text: String = descriptor[5..]
                    .iter()
                    .take_while(|&&byte| byte != b'\n' && byte != 0)
                    .map(|&byte| if byte.is_ascii_graphic() || byte == b' ' { byte as char } else { ' ' })
                    .collect();
                text.trim().to_string()
            })
            .filter(|name| !name.is_empty());
        Some(Edid { id: format!("{maker}-{product:04X}-{serial:08X}"), name })
    }
}

fn wayland_session() -> bool {
    let set = |name: &str| std::env::var_os(name).is_some_and(|value| !value.is_empty());
    std::env::var("XDG_SESSION_TYPE").is_ok_and(|kind| kind.eq_ignore_ascii_case("wayland")) || set("WAYLAND_DISPLAY")
}

/// The input thread's own connection, with raw events selected.
struct Watcher {
    conn: RustConnection,
    root: xproto::Window,
    /// The keycodes that produce Escape.
    escapes: Vec<u32>,
    held: bool,
    handler: Handler,
}

impl Watcher {
    fn open(handler: Handler) -> Result<Watcher, String> {
        let failed = |what: &str, why: String| format!("Vyuha cannot watch the mouse: {what} ({why}).");
        let (conn, screen) =
            RustConnection::connect(None).map_err(|error| failed("no connection to the X server", error.to_string()))?;
        let root = conn
            .setup()
            .roots
            .get(screen)
            .map(|screen| screen.root)
            .ok_or_else(|| failed("no connection to the X server", "no such screen".into()))?;

        // XInput 2.1, not 2.0: only from 2.1 do raw events reach a client
        // while another one (the window manager, during a window move) has
        // grabbed the pointer.
        let version = conn
            .xinput_xi_query_version(2, 1)
            .map_err(|error| error.to_string())
            .and_then(|cookie| cookie.reply().map_err(|error| error.to_string()))
            .map_err(|error| failed("the X server has no XInput 2", error))?;
        if version.major_version < 2 {
            return Err(failed("the X server has no XInput 2", format!("version {}", version.major_version)));
        }

        let mask = xinput::XIEventMask::RAW_BUTTON_PRESS
            | xinput::XIEventMask::RAW_BUTTON_RELEASE
            | xinput::XIEventMask::RAW_MOTION
            | xinput::XIEventMask::RAW_KEY_PRESS;
        let masks = [xinput::EventMask { deviceid: XI_ALL_MASTER_DEVICES, mask: vec![mask] }];
        conn.xinput_xi_select_events(root, &masks)
            .map_err(|error| error.to_string())
            .and_then(|cookie| cookie.check().map_err(|error| error.to_string()))
            .map_err(|error| failed("raw input events are refused", error))?;

        let escapes = escape_keycodes(&conn);
        Ok(Watcher { conn, root, escapes, held: false, handler })
    }

    fn run(mut self) {
        loop {
            let Ok(first) = self.conn.wait_for_event() else { return };
            let mut batch = vec![first];
            while let Ok(Some(event)) = self.conn.poll_for_event() {
                batch.push(event);
            }
            // Every position is asked for now, not read from the event (raw
            // motion carries device deltas, not a position), so of the
            // motion events waiting only the last says anything.
            let last_motion = batch.iter().rposition(|event| matches!(event, Event::XinputRawMotion(_)));
            for (index, event) in batch.iter().enumerate() {
                let alive = match event {
                    Event::XinputRawButtonPress(_) | Event::XinputRawButtonRelease(_) => self.pointer(false),
                    Event::XinputRawMotion(_) if Some(index) == last_motion => self.pointer(true),
                    Event::XinputRawKeyPress(key) if self.held && self.escapes.contains(&key.detail) => {
                        self.send(Input::Escape);
                        true
                    }
                    _ => true,
                };
                if !alive {
                    return;
                }
            }
        }
    }

    /// Raw events are copies: they cannot be kept from the app under the
    /// cursor, so the handler's answer (true to swallow) is ignored. Escape
    /// during a drag also reaches whatever has the keyboard.
    fn send(&mut self, input: Input) {
        let _ = (self.handler)(input);
    }

    /// Reads where the pointer is and whether the left button is down, and
    /// reports what changed. False when the connection is gone.
    ///
    /// The button comes from the pointer's state, not from the raw event's
    /// button number: a raw event carries the physical button, before the
    /// button mapping, so on a left-handed mapping it names the wrong one.
    /// The state is the logical button 1. Reading it on every event also
    /// rights a press or release that was missed.
    fn pointer(&mut self, motion: bool) -> bool {
        let Ok(cookie) = self.conn.query_pointer(self.root) else { return false };
        let reply = match cookie.reply() {
            Ok(reply) => reply,
            Err(x11rb::errors::ReplyError::ConnectionError(_)) => return false,
            Err(_) => return true,
        };
        if !reply.same_screen {
            return true;
        }
        let point = Point { x: reply.root_x as f64, y: reply.root_y as f64 };
        let down = reply.mask.contains(KeyButMask::BUTTON1);
        match (self.held, down) {
            (false, true) => {
                self.held = true;
                self.send(Input::Down(point));
            }
            (true, false) => {
                self.held = false;
                self.send(Input::Up(point));
            }
            (true, true) if motion => self.send(Input::Moved(point)),
            _ => {}
        }
        true
    }
}

/// Looked up once: a keyboard layout changed while running is not followed,
/// though Escape sits on the same key in practically all of them.
fn escape_keycodes(conn: &RustConnection) -> Vec<u32> {
    let (first, last) = (conn.setup().min_keycode, conn.setup().max_keycode);
    let count = last.saturating_sub(first).saturating_add(1);
    let Some(mapping) = conn.get_keyboard_mapping(first, count).ok().and_then(|cookie| cookie.reply().ok()) else {
        return Vec::new();
    };
    let per_keycode = mapping.keysyms_per_keycode as usize;
    if per_keycode == 0 {
        return Vec::new();
    }
    mapping
        .keysyms
        .chunks(per_keycode)
        .enumerate()
        .filter(|(_, keysyms)| keysyms.contains(&XK_ESCAPE))
        .map(|(index, _)| first as u32 + index as u32)
        .collect()
}

impl Desktop for System {
    type Window = Window;

    fn screens(&self) -> Vec<Screen> {
        self.conn().map(|conn| conn.screens()).unwrap_or_default()
    }

    fn trusted(&self, _prompt: bool) -> bool {
        true
    }

    fn watch(&self, handler: Handler) -> Result<(), String> {
        // Even with XWayland's DISPLAY: it shows X11 apps only, and no raw
        // input while a Wayland window has the pointer.
        if wayland_session() {
            return Err(WAYLAND.into());
        }
        if self.watching.swap(true, Ordering::SeqCst) {
            return Err("Vyuha is already watching the mouse.".into());
        }
        let started = Watcher::open(handler).and_then(|watcher| {
            std::thread::Builder::new()
                .name("vyuha-input".into())
                .spawn(move || watcher.run())
                .map(|_| ())
                .map_err(|error| format!("Vyuha cannot watch the mouse: no thread ({error})."))
        });
        if started.is_err() {
            self.watching.store(false, Ordering::SeqCst);
        }
        started
    }

    fn window_at(&self, point: Point) -> Option<Window> {
        self.conn()?.window_at(point).map(Window)
    }

    fn is_own(&self, window: &Window) -> bool {
        let Some(conn) = self.conn() else { return false };
        conn.property32(window.0, conn.atoms._NET_WM_PID, AtomEnum::CARDINAL).first() == Some(&std::process::id())
    }

    fn frame(&self, window: &Window) -> Option<Rect> {
        Some(self.conn()?.placement(window.0)?.visible())
    }

    fn set_frame(&self, window: &Window, frame: Rect) {
        if let Some(conn) = self.conn() {
            conn.set_frame(window.0, frame);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_edid_gives_a_stable_id_and_the_product_name() {
        let mut block = vec![0u8; 128];
        block[..8].copy_from_slice(&[0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0]);
        // "DEL": D=4, E=5, L=12 -> 00100 00101 01100.
        block[8..10].copy_from_slice(&0b0001_0000_1010_1100u16.to_be_bytes());
        block[10..12].copy_from_slice(&0xa0c7u16.to_le_bytes());
        block[12..16].copy_from_slice(&0x1234_5678u32.to_le_bytes());
        block[72..77].copy_from_slice(&[0, 0, 0, 0xfc, 0]);
        block[77..90].copy_from_slice(b"DELL U2720Q\n ");
        let edid = Edid::parse(&block).unwrap();
        assert_eq!(edid.id, "DEL-A0C7-12345678");
        assert_eq!(edid.name.as_deref(), Some("DELL U2720Q"));
        assert!(Edid::parse(&block[..100]).is_none());
        block[0] = 1;
        assert!(Edid::parse(&block).is_none());
    }

    #[test]
    fn the_scale_comes_from_xft_dpi() {
        assert_eq!(xft_dpi("Xcursor.size:\t24\nXft.dpi:\t144\nXft.antialias:\t1\n"), Some(144.0));
        assert_eq!(xft_dpi("Xft.antialias:\t1\n"), None);
        assert_eq!(xft_dpi("Xft.dpi:\t0\n"), None);
    }

    #[test]
    fn the_visible_frame_and_the_request_are_inverses() {
        // A decorated window: 4 px borders and a 30 px title bar.
        let decorated = Placement {
            outer: Rect::new(104.0, 130.0, 800.0, 600.0),
            border: 0.0,
            net: Extents { left: 4.0, right: 4.0, top: 30.0, bottom: 4.0 },
            gtk: Extents::default(),
        };
        assert_eq!(decorated.visible(), Rect::new(100.0, 100.0, 808.0, 634.0));
        // A client-side-decorated one: 26 px of shadow inside its window.
        let shadowed = Placement {
            outer: Rect::new(74.0, 74.0, 852.0, 652.0),
            border: 0.0,
            net: Extents::default(),
            gtk: Extents { left: 26.0, right: 26.0, top: 26.0, bottom: 26.0 },
        };
        assert_eq!(shadowed.visible(), Rect::new(100.0, 100.0, 800.0, 600.0));
    }

    #[test]
    fn a_work_area_is_cut_to_its_monitor() {
        let left = Rect::new(0.0, 0.0, 1920.0, 1080.0);
        let desktop = Rect::new(0.0, 27.0, 3840.0, 1053.0);
        assert_eq!(intersection(left, desktop), Some(Rect::new(0.0, 27.0, 1920.0, 1053.0)));
        assert_eq!(intersection(left, Rect::new(2000.0, 0.0, 10.0, 10.0)), None);
    }
}
