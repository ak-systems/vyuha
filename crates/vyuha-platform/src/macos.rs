//! macOS: the Accessibility API for other apps' windows, a session event tap
//! for the mouse, and NSScreen for the screens. Desktop units are points,
//! y-down from the primary display's top-left (Quartz coordinates).
use crate::{Desktop, Handler, Input, Point, Rect, Screen};
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2::{class, msg_send};
use objc2_foundation::{NSArray, NSDictionary, NSNumber, NSRect, NSString};
use std::ffi::{c_char, c_void, CString};
use std::sync::atomic::{AtomicBool, AtomicPtr, Ordering};

type CFTypeRef = *const c_void;
type CFStringRef = *const c_void;
type AXError = i32;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct CGSize {
    width: f64,
    height: f64,
}

type TapCallback = extern "C" fn(proxy: *const c_void, kind: u32, event: *const c_void, refcon: *mut c_void) -> *const c_void;

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kCFRunLoopCommonModes: CFStringRef;
    static kCFBooleanTrue: CFTypeRef;
    static kCFTypeDictionaryKeyCallBacks: c_void;
    static kCFTypeDictionaryValueCallBacks: c_void;
    fn CFRetain(value: CFTypeRef) -> CFTypeRef;
    fn CFRelease(value: CFTypeRef);
    fn CFGetTypeID(value: CFTypeRef) -> usize;
    fn CFEqual(a: CFTypeRef, b: CFTypeRef) -> u8;
    fn CFStringGetTypeID() -> usize;
    fn CFStringCreateWithCString(allocator: *const c_void, text: *const c_char, encoding: u32) -> CFStringRef;
    fn CFStringGetLength(text: CFStringRef) -> isize;
    fn CFStringGetMaximumSizeForEncoding(length: isize, encoding: u32) -> isize;
    fn CFStringGetCString(text: CFStringRef, buffer: *mut c_char, size: isize, encoding: u32) -> u8;
    fn CFUUIDCreateString(allocator: *const c_void, uuid: CFTypeRef) -> CFStringRef;
    fn CFDictionaryCreate(allocator: *const c_void, keys: *const CFTypeRef, values: *const CFTypeRef, count: isize, key_callbacks: *const c_void, value_callbacks: *const c_void) -> CFTypeRef;
    fn CFMachPortCreateRunLoopSource(allocator: *const c_void, port: *const c_void, order: isize) -> *const c_void;
    fn CFRunLoopGetMain() -> *const c_void;
    fn CFRunLoopAddSource(run_loop: *const c_void, source: *const c_void, mode: CFStringRef);
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventTapCreate(tap: u32, place: u32, options: u32, events: u64, callback: TapCallback, refcon: *mut c_void) -> *const c_void;
    fn CGEventTapEnable(tap: *const c_void, enable: bool);
    fn CGEventGetLocation(event: *const c_void) -> CGPoint;
    fn CGEventGetIntegerValueField(event: *const c_void, field: u32) -> i64;
    fn CGDisplayCreateUUIDFromDisplayID(display: u32) -> CFTypeRef;
}

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    static kAXTrustedCheckOptionPrompt: CFStringRef;
    fn AXIsProcessTrusted() -> u8;
    fn AXIsProcessTrustedWithOptions(options: CFTypeRef) -> u8;
    fn AXUIElementCreateSystemWide() -> CFTypeRef;
    fn AXUIElementSetMessagingTimeout(element: CFTypeRef, seconds: f32) -> AXError;
    fn AXUIElementCopyElementAtPosition(application: CFTypeRef, x: f32, y: f32, element: *mut CFTypeRef) -> AXError;
    fn AXUIElementCopyAttributeValue(element: CFTypeRef, attribute: CFStringRef, value: *mut CFTypeRef) -> AXError;
    fn AXUIElementSetAttributeValue(element: CFTypeRef, attribute: CFStringRef, value: CFTypeRef) -> AXError;
    fn AXUIElementGetPid(element: CFTypeRef, pid: *mut i32) -> AXError;
    fn AXUIElementGetTypeID() -> usize;
    fn AXValueGetTypeID() -> usize;
    fn AXValueCreate(kind: u32, value: *const c_void) -> CFTypeRef;
    fn AXValueGetValue(value: CFTypeRef, kind: u32, out: *mut c_void) -> u8;
}

// NSScreen lives in AppKit.
#[link(name = "AppKit", kind = "framework")]
extern "C" {}

const UTF8: u32 = 0x0800_0100;
const AX_POINT: u32 = 1;
const AX_SIZE: u32 = 2;
/// How long one call may wait on the app that owns the window. A busy app
/// must not stall the event tap, which every mouse event passes through.
const TIMEOUT: f32 = 0.15;

const LEFT_DOWN: u32 = 1;
const LEFT_UP: u32 = 2;
const LEFT_DRAGGED: u32 = 6;
const KEY_DOWN: u32 = 10;
const TAP_DISABLED_BY_TIMEOUT: u32 = 0xFFFF_FFFE;
const TAP_DISABLED_BY_USER: u32 = 0xFFFF_FFFF;
const KEYCODE_FIELD: u32 = 9;
const ESCAPE: i64 = 53;

/// A CoreFoundation object this value owns one reference to.
struct Owned(CFTypeRef);

impl Owned {
    /// Takes over a +1 reference; `None` for null.
    fn take(value: CFTypeRef) -> Option<Owned> {
        (!value.is_null()).then_some(Owned(value))
    }
}

impl Clone for Owned {
    fn clone(&self) -> Owned {
        Owned(unsafe { CFRetain(self.0) })
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) }
    }
}

// CoreFoundation objects may be retained, released and (for AXUIElement)
// messaged from any thread.
unsafe impl Send for Owned {}
unsafe impl Sync for Owned {}

fn cfstring(text: &str) -> Owned {
    let c = CString::new(text).expect("no NUL in an attribute name");
    Owned(unsafe { CFStringCreateWithCString(std::ptr::null(), c.as_ptr(), UTF8) })
}

fn string(value: CFStringRef) -> Option<String> {
    unsafe {
        let size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(value), UTF8) + 1;
        let mut buffer = vec![0u8; size as usize];
        if CFStringGetCString(value, buffer.as_mut_ptr().cast(), size, UTF8) == 0 {
            return None;
        }
        let end = buffer.iter().position(|b| *b == 0).unwrap_or(buffer.len());
        buffer.truncate(end);
        String::from_utf8(buffer).ok()
    }
}

fn attribute(element: &Owned, name: &str) -> Option<Owned> {
    let mut value: CFTypeRef = std::ptr::null();
    let status = unsafe { AXUIElementCopyAttributeValue(element.0, cfstring(name).0, &mut value) };
    if status != 0 {
        return None;
    }
    Owned::take(value)
}

fn element_attribute(element: &Owned, name: &str) -> Option<Owned> {
    let value = attribute(element, name)?;
    if unsafe { CFGetTypeID(value.0) != AXUIElementGetTypeID() } {
        return None;
    }
    unsafe { AXUIElementSetMessagingTimeout(value.0, TIMEOUT) };
    Some(value)
}

/// Another app's window, as the Accessibility API names it.
#[derive(Clone)]
pub struct Window(Owned);

pub struct System {
    watching: AtomicBool,
}

impl System {
    pub fn new() -> System {
        System { watching: AtomicBool::new(false) }
    }
}

impl Default for System {
    fn default() -> Self {
        System::new()
    }
}

static TAP: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

extern "C" fn tapped(_proxy: *const c_void, kind: u32, event: *const c_void, refcon: *mut c_void) -> *const c_void {
    let handler = unsafe { &mut *(refcon as *mut Handler) };
    let at = || {
        let p = unsafe { CGEventGetLocation(event) };
        Point { x: p.x, y: p.y }
    };
    let swallow = match kind {
        TAP_DISABLED_BY_TIMEOUT | TAP_DISABLED_BY_USER => {
            // The system switches a slow tap off; without this the app goes deaf.
            let tap = TAP.load(Ordering::Relaxed);
            if !tap.is_null() {
                unsafe { CGEventTapEnable(tap, true) };
            }
            handler(Input::Cancelled)
        }
        LEFT_DOWN => handler(Input::Down(at())),
        LEFT_DRAGGED => handler(Input::Moved(at())),
        LEFT_UP => handler(Input::Up(at())),
        KEY_DOWN if unsafe { CGEventGetIntegerValueField(event, KEYCODE_FIELD) } == ESCAPE => handler(Input::Escape),
        _ => false,
    };
    if swallow && kind == KEY_DOWN { std::ptr::null() } else { event }
}

impl Desktop for System {
    type Window = Window;

    fn screens(&self) -> Vec<Screen> {
        let mut found = Vec::new();
        unsafe {
            let screens: Retained<NSArray<AnyObject>> = msg_send![class!(NSScreen), screens];
            let mut primary_height = 0.0;
            for (index, screen) in screens.iter().enumerate() {
                let frame: NSRect = msg_send![&*screen, frame];
                let visible: NSRect = msg_send![&*screen, visibleFrame];
                let scale: f64 = msg_send![&*screen, backingScaleFactor];
                let name: Retained<NSString> = msg_send![&*screen, localizedName];
                let description: Retained<NSDictionary<NSString, AnyObject>> = msg_send![&*screen, deviceDescription];
                let number: Option<Retained<NSNumber>> = msg_send![&*description, objectForKey: &*NSString::from_str("NSScreenNumber")];
                let display = number.map(|n| n.unsignedIntValue()).unwrap_or(0);
                if index == 0 {
                    primary_height = frame.size.height;
                }
                // Cocoa rects are y-up from the primary display's bottom-left.
                let flip = |r: NSRect| Rect::new(r.origin.x, primary_height - (r.origin.y + r.size.height), r.size.width, r.size.height);
                // The system's UUID for the monitor; its numeric id changes
                // with the port it is plugged into.
                let id = Owned::take(CGDisplayCreateUUIDFromDisplayID(display))
                    .and_then(|uuid| Owned::take(CFUUIDCreateString(std::ptr::null(), uuid.0)))
                    .and_then(|text| string(text.0))
                    .unwrap_or_else(|| format!("display-{display}"));
                found.push(Screen { id, name: name.to_string(), frame: flip(frame), work: flip(visible), scale, units_per_point: 1.0 });
            }
        }
        found
    }

    fn trusted(&self, prompt: bool) -> bool {
        unsafe {
            if !prompt {
                return AXIsProcessTrusted() != 0;
            }
            let keys = [kAXTrustedCheckOptionPrompt];
            let values = [kCFBooleanTrue];
            let options = Owned::take(CFDictionaryCreate(
                std::ptr::null(),
                keys.as_ptr(),
                values.as_ptr(),
                1,
                &kCFTypeDictionaryKeyCallBacks as *const c_void,
                &kCFTypeDictionaryValueCallBacks as *const c_void,
            ));
            AXIsProcessTrustedWithOptions(options.as_ref().map(|o| o.0).unwrap_or(std::ptr::null())) != 0
        }
    }

    fn watch(&self, handler: Handler) -> Result<(), String> {
        if !self.trusted(false) {
            return Err("Vyuha needs the Accessibility permission to see drags and move windows.".into());
        }
        if self.watching.swap(true, Ordering::SeqCst) {
            return Err("Already watching.".into());
        }
        let mask = (1u64 << LEFT_DOWN) | (1 << LEFT_DRAGGED) | (1 << LEFT_UP) | (1 << KEY_DOWN);
        let refcon = Box::into_raw(Box::new(handler));
        unsafe {
            // A session tap, at the head, able to swallow (for Escape).
            let tap = CGEventTapCreate(1, 0, 0, mask, tapped, refcon.cast());
            if tap.is_null() {
                drop(Box::from_raw(refcon));
                self.watching.store(false, Ordering::SeqCst);
                return Err("macOS did not let Vyuha watch the mouse. Check Accessibility in System Settings.".into());
            }
            TAP.store(tap as *mut c_void, Ordering::Relaxed);
            let source = CFMachPortCreateRunLoopSource(std::ptr::null(), tap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
            CGEventTapEnable(tap, true);
        }
        Ok(())
    }

    fn window_at(&self, point: Point) -> Option<Window> {
        let system = Owned::take(unsafe { AXUIElementCreateSystemWide() })?;
        let mut found: CFTypeRef = std::ptr::null();
        unsafe {
            AXUIElementSetMessagingTimeout(system.0, TIMEOUT);
            if AXUIElementCopyElementAtPosition(system.0, point.x as f32, point.y as f32, &mut found) != 0 {
                return None;
            }
        }
        let mut element = Owned::take(found)?;
        unsafe { AXUIElementSetMessagingTimeout(element.0, TIMEOUT) };
        let window_role = cfstring("AXWindow");
        for _ in 0..16 {
            if let Some(role) = attribute(&element, "AXRole") {
                if unsafe { CFGetTypeID(role.0) == CFStringGetTypeID() && CFEqual(role.0, window_role.0) != 0 } {
                    return Some(Window(element));
                }
            }
            if let Some(window) = element_attribute(&element, "AXWindow") {
                return Some(Window(window));
            }
            element = element_attribute(&element, "AXParent")?;
        }
        None
    }

    fn is_own(&self, window: &Window) -> bool {
        let mut pid = 0;
        unsafe { AXUIElementGetPid(window.0 .0, &mut pid) };
        pid == std::process::id() as i32
    }

    fn frame(&self, window: &Window) -> Option<Rect> {
        let (position, size) = (attribute(&window.0, "AXPosition")?, attribute(&window.0, "AXSize")?);
        let (mut origin, mut extent) = (CGPoint::default(), CGSize::default());
        unsafe {
            if CFGetTypeID(position.0) != AXValueGetTypeID() || CFGetTypeID(size.0) != AXValueGetTypeID() {
                return None;
            }
            if AXValueGetValue(position.0, AX_POINT, (&mut origin as *mut CGPoint).cast()) == 0 || AXValueGetValue(size.0, AX_SIZE, (&mut extent as *mut CGSize).cast()) == 0 {
                return None;
            }
        }
        Some(Rect::new(origin.x, origin.y, extent.width, extent.height))
    }

    fn set_frame(&self, window: &Window, frame: Rect) {
        let origin = CGPoint { x: frame.x, y: frame.y };
        let extent = CGSize { width: frame.width, height: frame.height };
        unsafe {
            let (Some(position), Some(size)) = (Owned::take(AXValueCreate(AX_POINT, (&origin as *const CGPoint).cast())), Owned::take(AXValueCreate(AX_SIZE, (&extent as *const CGSize).cast()))) else { return };
            let (position_name, size_name) = (cfstring("AXPosition"), cfstring("AXSize"));
            // Size, position, size: a window moving to a smaller display is
            // clamped on the first resize, and one near an edge on the move.
            AXUIElementSetAttributeValue(window.0 .0, size_name.0, size.0);
            AXUIElementSetAttributeValue(window.0 .0, position_name.0, position.0);
            AXUIElementSetAttributeValue(window.0 .0, size_name.0, size.0);
        }
    }
}
