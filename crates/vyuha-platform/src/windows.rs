//! Windows: low-level mouse and keyboard hooks, and the frames of other
//! apps' windows through user32 and DWM.
//!
//! Desktop units are physical pixels. The process must be per-monitor DPI
//! aware (v2, from the app manifest): everything here assumes that the
//! coordinates user32 hands out are not virtualised.

use crate::{Desktop, Handler, Input, Point, Rect, Screen};
use std::ffi::c_void;
use std::mem::size_of;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Mutex, TryLockError};
use std::time::{Duration, Instant};
use windows::core::{BOOL, PCWSTR};
use windows::Win32::Devices::Display::{
    DisplayConfigGetDeviceInfo, GetDisplayConfigBufferSizes, QueryDisplayConfig, DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME,
    DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME, DISPLAYCONFIG_DEVICE_INFO_HEADER, DISPLAYCONFIG_MODE_INFO, DISPLAYCONFIG_PATH_INFO,
    DISPLAYCONFIG_SOURCE_DEVICE_NAME, DISPLAYCONFIG_TARGET_DEVICE_NAME, QDC_ONLY_ACTIVE_PATHS,
};
use windows::Win32::Foundation::{ERROR_INSUFFICIENT_BUFFER, ERROR_SUCCESS, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_EXTENDED_FRAME_BOUNDS};
use windows::Win32::Graphics::Gdi::{
    EnumDisplayDevicesW, EnumDisplayMonitors, GetMonitorInfoW, MonitorFromRect, MonitorFromWindow, DISPLAY_DEVICEW, DISPLAY_DEVICE_ACTIVE, HDC,
    HMONITOR, MONITORINFO, MONITORINFOEXW, MONITOR_DEFAULTTONEAREST,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::GetCurrentProcessId;
use windows::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI};
use windows::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE;
use windows::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, DispatchMessageW, GetAncestor, GetClassNameW, GetMessageW, GetWindowLongW, GetWindowRect, GetWindowThreadProcessId, IsIconic,
    IsWindow, IsWindowVisible, IsZoomed, SetWindowPos, SetWindowsHookExW, ShowWindow, UnhookWindowsHookEx, EDD_GET_DEVICE_INTERFACE_NAME, GA_ROOT,
    GWL_STYLE, HC_ACTION, HHOOK, KBDLLHOOKSTRUCT, MONITORINFOF_PRIMARY, MSG, MSLLHOOKSTRUCT, SWP_ASYNCWINDOWPOS, SWP_NOACTIVATE, SWP_NOZORDER,
    SW_RESTORE, WH_KEYBOARD_LL, WH_MOUSE_LL, WM_KEYDOWN, WM_KEYUP, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_SYSKEYDOWN, WM_SYSKEYUP,
    WS_THICKFRAME, WindowFromPoint,
};

/// The Windows desktop.
pub struct System;

impl System {
    pub fn new() -> System {
        System
    }
}

impl Default for System {
    fn default() -> Self {
        System::new()
    }
}

/// A top-level window: its `HWND`, as a number so that it can cross threads.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Window(isize);

impl Window {
    fn hwnd(&self) -> HWND {
        HWND(self.0 as *mut c_void)
    }
}

impl Desktop for System {
    type Window = Window;

    fn screens(&self) -> Vec<Screen> {
        let names = display_names();
        let mut screens: Vec<(bool, Screen)> = monitors().into_iter().filter_map(|monitor| screen(monitor, &names)).collect();
        // Stable: the others keep the order Windows enumerates them in.
        screens.sort_by_key(|(primary, _)| !*primary);
        screens.into_iter().map(|(_, screen)| screen).collect()
    }

    fn trusted(&self, _prompt: bool) -> bool {
        true
    }

    fn watch(&self, handler: Handler) -> Result<(), String> {
        if WATCHING.swap(true, Ordering::SeqCst) {
            return Err("The mouse is already being watched.".into());
        }
        set_handler(Some(handler));
        let (ready, installed) = mpsc::channel::<Result<(), String>>();
        let spawned = std::thread::Builder::new().name("vyuha-input".into()).spawn(move || pump(ready));
        let result = match spawned {
            Err(error) => Err(format!("Could not start the thread that watches the mouse: {error}")),
            Ok(_) => installed.recv().unwrap_or_else(|_| Err("The thread that watches the mouse stopped.".into())),
        };
        if result.is_err() {
            set_handler(None);
            WATCHING.store(false, Ordering::SeqCst);
        }
        result
    }

    fn window_at(&self, point: Point) -> Option<Window> {
        let at = POINT { x: point.x.round() as i32, y: point.y.round() as i32 };
        // SAFETY: plain user32 queries; a null or stale handle only makes them fail.
        let root = unsafe {
            let under = WindowFromPoint(at);
            if under.0.is_null() {
                return None;
            }
            let root = GetAncestor(under, GA_ROOT);
            if root.0.is_null() || !IsWindowVisible(root).as_bool() || IsIconic(root).as_bool() {
                return None;
            }
            // A window that cannot be resized cannot be fitted to a zone.
            if GetWindowLongW(root, GWL_STYLE) as u32 & WS_THICKFRAME.0 == 0 {
                return None;
            }
            root
        };
        let class = class_name(root);
        if SHELL_CLASSES.contains(&class.as_str()) {
            return None;
        }
        Some(Window(root.0 as isize))
    }

    fn is_own(&self, window: &Window) -> bool {
        let mut process = 0u32;
        // SAFETY: `process` outlives the call; a stale handle leaves it 0.
        let thread = unsafe { GetWindowThreadProcessId(window.hwnd(), Some(&mut process)) };
        // SAFETY: no arguments, cannot fail.
        thread != 0 && process == unsafe { GetCurrentProcessId() }
    }

    fn frame(&self, window: &Window) -> Option<Rect> {
        let hwnd = window.hwnd();
        visible_rect(hwnd).or_else(|| window_rect(hwnd)).map(to_rect)
    }

    fn set_frame(&self, window: &Window, frame: Rect) {
        let hwnd = window.hwnd();
        // Each edge rounded by itself, so that neighbouring zones still meet.
        let wanted = RECT {
            left: frame.x.round() as i32,
            top: frame.y.round() as i32,
            right: (frame.x + frame.width).round() as i32,
            bottom: (frame.y + frame.height).round() as i32,
        };
        if wanted.right <= wanted.left || wanted.bottom <= wanted.top {
            return;
        }
        // SAFETY: user32 calls on a handle that may be stale, which they report.
        let (from, to) = unsafe {
            if !IsWindow(Some(hwnd)).as_bool() {
                return;
            }
            if IsZoomed(hwnd).as_bool() {
                // A maximised window ignores a new size until it is restored.
                let _ = ShowWindow(hwnd, SW_RESTORE);
            }
            (MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), MonitorFromRect(&wanted, MONITOR_DEFAULTTONEAREST))
        };
        place(hwnd, wanted);
        if from == to {
            return;
        }
        // The invisible borders are sized for the monitor's DPI, and an app
        // told of a new DPI resizes itself: once the window has arrived on the
        // other monitor, measure the borders again and place it once more.
        let deadline = Instant::now() + ARRIVAL_LIMIT;
        loop {
            std::thread::sleep(Duration::from_millis(10));
            // SAFETY: as above.
            let now = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
            if (now == to && borders(hwnd).is_some()) || Instant::now() >= deadline {
                break;
            }
        }
        std::thread::sleep(SETTLE);
        place(hwnd, wanted);
    }
}

/// The desktop itself and the taskbars: never something to snap.
const SHELL_CLASSES: [&str; 4] = ["Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd"];
/// How long a window moved to another monitor is given to arrive there.
const ARRIVAL_LIMIT: Duration = Duration::from_millis(300);
/// And then for its app to finish answering the change of DPI.
const SETTLE: Duration = Duration::from_millis(30);
/// An invisible border is a few pixels per side, more at a high DPI. Anything
/// else is DWM and user32 disagreeing for a moment about where the window is.
const BORDER_LIMIT: i32 = 64;

// ---------------------------------------------------------------- windows

fn class_name(hwnd: HWND) -> String {
    let mut buffer = [0u16; 64];
    // SAFETY: the buffer is ours and its length is passed with it.
    let length = unsafe { GetClassNameW(hwnd, &mut buffer) };
    let length = usize::try_from(length).unwrap_or(0).min(buffer.len());
    String::from_utf16_lossy(&buffer[..length])
}

/// The window as user32 has it: with the invisible resize borders.
fn window_rect(hwnd: HWND) -> Option<RECT> {
    let mut rect = RECT::default();
    // SAFETY: `rect` outlives the call.
    unsafe { GetWindowRect(hwnd, &mut rect) }.ok()?;
    Some(rect)
}

/// The window as the user sees it, from DWM. In physical pixels whatever the
/// DPI awareness, which with per-monitor awareness is what user32 uses too.
fn visible_rect(hwnd: HWND) -> Option<RECT> {
    let mut rect = RECT::default();
    // SAFETY: the attribute is a RECT, and its size is passed with it.
    unsafe { DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, (&raw mut rect).cast::<c_void>(), size_of::<RECT>() as u32) }.ok()?;
    (rect.right > rect.left && rect.bottom > rect.top).then_some(rect)
}

fn to_rect(rect: RECT) -> Rect {
    Rect::new(rect.left as f64, rect.top as f64, (rect.right - rect.left) as f64, (rect.bottom - rect.top) as f64)
}

/// How far the window's own rectangle reaches beyond what the user sees:
/// left, top, right, bottom. `None` when it cannot be measured.
fn borders(hwnd: HWND) -> Option<[i32; 4]> {
    let (outer, inner) = (window_rect(hwnd)?, visible_rect(hwnd)?);
    let sides = [inner.left - outer.left, inner.top - outer.top, outer.right - inner.right, outer.bottom - inner.bottom];
    sides.iter().all(|side| (0..=BORDER_LIMIT).contains(side)).then_some(sides)
}

/// Asks the window to take the place where what the user sees fills `wanted`.
/// Asynchronous: an app that does not answer cannot hold this thread.
fn place(hwnd: HWND, wanted: RECT) {
    let [left, top, right, bottom] = borders(hwnd).unwrap_or([0; 4]);
    let (x, y) = (wanted.left - left, wanted.top - top);
    let (width, height) = (wanted.right - wanted.left + left + right, wanted.bottom - wanted.top + top + bottom);
    // SAFETY: a stale handle, or a window of a more privileged process, only
    // makes the call fail, and then there is nothing to do.
    let _ = unsafe { SetWindowPos(hwnd, None, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS) };
}

// ---------------------------------------------------------------- screens

fn monitors() -> Vec<HMONITOR> {
    unsafe extern "system" fn collect(monitor: HMONITOR, _: HDC, _: *mut RECT, data: LPARAM) -> BOOL {
        // SAFETY: `data` is the Vec below, alive for the whole enumeration,
        // which runs on the calling thread.
        let found = unsafe { &mut *(data.0 as *mut Vec<HMONITOR>) };
        found.push(monitor);
        BOOL(1)
    }
    let mut found: Vec<HMONITOR> = Vec::new();
    // SAFETY: the callback only touches `found`, which outlives the call.
    let _ = unsafe { EnumDisplayMonitors(None, None, Some(collect), LPARAM(&raw mut found as isize)) };
    found
}

/// What the display configuration says of one active output.
struct DisplayName {
    /// The GDI name of the source, `\\.\DISPLAY1`: what a monitor is matched by.
    gdi: String,
    friendly: String,
    path: String,
}

fn screen(monitor: HMONITOR, names: &[DisplayName]) -> Option<(bool, Screen)> {
    let mut info = MONITORINFOEXW::default();
    info.monitorInfo.cbSize = size_of::<MONITORINFOEXW>() as u32;
    // SAFETY: MONITORINFOEXW begins with a MONITORINFO, and cbSize tells the
    // call that the longer structure is behind the pointer.
    if !unsafe { GetMonitorInfoW(monitor, (&raw mut info).cast::<MONITORINFO>()) }.as_bool() {
        return None;
    }
    let gdi = wide(&info.szDevice);
    let configured = names.iter().find(|name| name.gdi == gdi);
    let name = [
        configured.map(|name| name.friendly.clone()),
        display_device(&info.szDevice, 0).map(|device| wide(&device.DeviceString)),
        Some(gdi.clone()),
    ];
    let id = [
        configured.map(|name| name.path.clone()),
        display_device(&info.szDevice, EDD_GET_DEVICE_INTERFACE_NAME).map(|device| wide(&device.DeviceID)),
        Some(gdi.clone()),
    ];
    let (mut dpi_x, mut dpi_y) = (0u32, 0u32);
    // SAFETY: both out-parameters outlive the call.
    let scale = match unsafe { GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi_x, &mut dpi_y) } {
        Ok(()) if dpi_x > 0 => dpi_x as f64 / 96.0,
        _ => 1.0,
    };
    let screen = Screen {
        id: first_filled(id),
        name: first_filled(name),
        frame: to_rect(info.monitorInfo.rcMonitor),
        work: to_rect(info.monitorInfo.rcWork),
        scale,
        units_per_point: scale,
    };
    Some((info.monitorInfo.dwFlags & MONITORINFOF_PRIMARY != 0, screen))
}

fn first_filled(candidates: [Option<String>; 3]) -> String {
    candidates.into_iter().flatten().find(|candidate| !candidate.trim().is_empty()).unwrap_or_default()
}

/// A NUL-terminated UTF-16 buffer as a String.
fn wide(buffer: &[u16]) -> String {
    let length = buffer.iter().position(|unit| *unit == 0).unwrap_or(buffer.len());
    String::from_utf16_lossy(&buffer[..length])
}

/// The monitor attached to a GDI display (`\\.\DISPLAY1`), the active one if
/// several mirror it. With `EDD_GET_DEVICE_INTERFACE_NAME` its `DeviceID` is
/// the monitor's device path.
fn display_device(gdi: &[u16; 32], flags: u32) -> Option<DISPLAY_DEVICEW> {
    let mut first = None;
    for index in 0..16 {
        let mut device = DISPLAY_DEVICEW { cb: size_of::<DISPLAY_DEVICEW>() as u32, ..Default::default() };
        // SAFETY: `gdi` is NUL-terminated (it comes zeroed from
        // GetMonitorInfoW, which writes at most 31 characters), and `cb`
        // tells the call how much it may write.
        if !unsafe { EnumDisplayDevicesW(PCWSTR(gdi.as_ptr()), index, &mut device, flags) }.as_bool() {
            break;
        }
        if device.StateFlags.0 & DISPLAY_DEVICE_ACTIVE.0 != 0 {
            return Some(device);
        }
        first.get_or_insert(device);
    }
    first
}

/// The friendly name and device path of every active output, by GDI name.
/// Empty when the display configuration cannot be read.
fn display_names() -> Vec<DisplayName> {
    let mut paths: Vec<DISPLAYCONFIG_PATH_INFO> = Vec::new();
    let mut modes: Vec<DISPLAYCONFIG_MODE_INFO> = Vec::new();
    // The configuration can change between the two calls: ask again then.
    let mut read = false;
    for _ in 0..4 {
        let (mut path_count, mut mode_count) = (0u32, 0u32);
        // SAFETY: both counts outlive the call.
        if unsafe { GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut path_count, &mut mode_count) } != ERROR_SUCCESS {
            return Vec::new();
        }
        paths.clear();
        paths.resize(path_count as usize, DISPLAYCONFIG_PATH_INFO::default());
        modes.clear();
        modes.resize(mode_count as usize, DISPLAYCONFIG_MODE_INFO::default());
        // SAFETY: the buffers hold as many elements as the counts say, and
        // the call writes back how many it filled.
        let status = unsafe { QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &mut path_count, paths.as_mut_ptr(), &mut mode_count, modes.as_mut_ptr(), None) };
        if status == ERROR_SUCCESS {
            paths.truncate(path_count as usize);
            read = true;
            break;
        }
        if status != ERROR_INSUFFICIENT_BUFFER {
            return Vec::new();
        }
    }
    if !read {
        return Vec::new();
    }
    let mut names: Vec<DisplayName> = Vec::new();
    for path in &paths {
        let mut source = DISPLAYCONFIG_SOURCE_DEVICE_NAME {
            header: DISPLAYCONFIG_DEVICE_INFO_HEADER {
                r#type: DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME,
                size: size_of::<DISPLAYCONFIG_SOURCE_DEVICE_NAME>() as u32,
                adapterId: path.sourceInfo.adapterId,
                id: path.sourceInfo.id,
            },
            ..Default::default()
        };
        let mut target = DISPLAYCONFIG_TARGET_DEVICE_NAME {
            header: DISPLAYCONFIG_DEVICE_INFO_HEADER {
                r#type: DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME,
                size: size_of::<DISPLAYCONFIG_TARGET_DEVICE_NAME>() as u32,
                adapterId: path.targetInfo.adapterId,
                id: path.targetInfo.id,
            },
            ..Default::default()
        };
        // SAFETY: each packet begins with its header, whose `size` is that of
        // the whole packet.
        let fetched = unsafe { DisplayConfigGetDeviceInfo(&mut source.header) == 0 && DisplayConfigGetDeviceInfo(&mut target.header) == 0 };
        if !fetched {
            continue;
        }
        let gdi = wide(&source.viewGdiDeviceName);
        // Mirrored outputs share a source: the first one names it.
        if names.iter().any(|name| name.gdi == gdi) {
            continue;
        }
        names.push(DisplayName { gdi, friendly: wide(&target.monitorFriendlyDeviceName), path: wide(&target.monitorDevicePath) });
    }
    names
}

// ------------------------------------------------------------------ input

static WATCHING: AtomicBool = AtomicBool::new(false);
/// Low-level hook procedures get no pointer of ours: the handler lives here.
static HANDLER: Mutex<Option<Handler>> = Mutex::new(None);
/// The left button is held, as far as the hook has seen.
static LEFT_DOWN: AtomicBool = AtomicBool::new(false);
/// An Escape was swallowed and its key is still held: its repeats and its
/// release are swallowed too, or the app would see half a keystroke.
static ESCAPE_SWALLOWED: AtomicBool = AtomicBool::new(false);

fn set_handler(handler: Option<Handler>) {
    *HANDLER.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = handler;
}

/// Hands the handler one input. False when there is none, or when it is
/// already running on this thread (a hook called from inside the handler).
fn deliver(input: Input) -> bool {
    let mut guard = match HANDLER.try_lock() {
        Ok(guard) => guard,
        Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
        Err(TryLockError::WouldBlock) => return false,
    };
    match guard.as_mut() {
        Some(handler) => handler(input),
        None => false,
    }
}

/// The hook thread: installs both hooks, says how that went, and then pumps
/// messages for as long as the process lives. Windows calls a low-level hook
/// on the thread that installed it, through that thread's message loop.
fn pump(ready: mpsc::Sender<Result<(), String>>) {
    // SAFETY: a null name asks for the handle of this executable.
    let module = unsafe { GetModuleHandleW(PCWSTR::null()) }.ok().map(|module| HINSTANCE(module.0));
    // SAFETY: the procedures are `extern "system"` functions of this module
    // that live as long as the process; thread 0 makes the hooks global.
    let mouse = match unsafe { SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_hook), module, 0) } {
        Ok(hook) => hook,
        Err(error) => {
            let _ = ready.send(Err(format!("Windows did not let Vyuha watch the mouse: {}", error.message())));
            return;
        }
    };
    // SAFETY: as above.
    let keyboard: HHOOK = match unsafe { SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard_hook), module, 0) } {
        Ok(hook) => hook,
        Err(error) => {
            // SAFETY: the hook was installed just above, by this thread.
            let _ = unsafe { UnhookWindowsHookEx(mouse) };
            let _ = ready.send(Err(format!("Windows did not let Vyuha watch the keyboard: {}", error.message())));
            return;
        }
    };
    let _ = ready.send(Ok(()));
    let mut message = MSG::default();
    // SAFETY: `message` outlives the loop. GetMessageW answers 0 for WM_QUIT
    // and -1 for an error; either ends the loop.
    unsafe {
        while GetMessageW(&mut message, None, 0, 0).0 > 0 {
            DispatchMessageW(&message);
        }
        let _ = UnhookWindowsHookEx(keyboard);
        let _ = UnhookWindowsHookEx(mouse);
    }
}

/// SAFETY: called by Windows only, as a `WH_MOUSE_LL` procedure.
unsafe extern "system" fn mouse_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && lparam.0 != 0 {
        // SAFETY: with HC_ACTION, lparam points to an MSLLHOOKSTRUCT that
        // lives for the length of this call.
        let at = unsafe { (*(lparam.0 as *const MSLLHOOKSTRUCT)).pt };
        let point = Point { x: at.x as f64, y: at.y as f64 };
        match wparam.0 as u32 {
            WM_LBUTTONDOWN => {
                LEFT_DOWN.store(true, Ordering::SeqCst);
                deliver(Input::Down(point));
            }
            WM_MOUSEMOVE if LEFT_DOWN.load(Ordering::SeqCst) => {
                deliver(Input::Moved(point));
            }
            WM_LBUTTONUP => {
                LEFT_DOWN.store(false, Ordering::SeqCst);
                deliver(Input::Up(point));
            }
            _ => {}
        }
    }
    // Mouse events are never swallowed.
    // SAFETY: passes on exactly what was received.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

/// SAFETY: called by Windows only, as a `WH_KEYBOARD_LL` procedure.
unsafe extern "system" fn keyboard_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && lparam.0 != 0 {
        // SAFETY: with HC_ACTION, lparam points to a KBDLLHOOKSTRUCT that
        // lives for the length of this call.
        let key = unsafe { (*(lparam.0 as *const KBDLLHOOKSTRUCT)).vkCode };
        if key == u32::from(VK_ESCAPE.0) {
            match wparam.0 as u32 {
                WM_KEYDOWN | WM_SYSKEYDOWN => {
                    if ESCAPE_SWALLOWED.load(Ordering::SeqCst) {
                        return LRESULT(1);
                    }
                    if LEFT_DOWN.load(Ordering::SeqCst) && deliver(Input::Escape) {
                        ESCAPE_SWALLOWED.store(true, Ordering::SeqCst);
                        return LRESULT(1);
                    }
                }
                WM_KEYUP | WM_SYSKEYUP if ESCAPE_SWALLOWED.swap(false, Ordering::SeqCst) => {
                    return LRESULT(1);
                }
                _ => {}
            }
        }
    }
    // SAFETY: passes on exactly what was received.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}
