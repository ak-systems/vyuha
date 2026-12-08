//! The tray (menu-bar) icon and its menu: a layout for each connected
//! display, the editor, the account, and the switches.
use crate::{model, open_editor, update, App, Shared};
use std::sync::atomic::Ordering;
use tauri::image::Image;
use tauri::menu::{CheckMenuItemBuilder, Menu, MenuBuilder, MenuItemBuilder, SubmenuBuilder};
use tauri::tray::TrayIconBuilder;
use tauri::{Manager, Wry};
use tauri_plugin_autostart::ManagerExt;

const TRAY: &str = "vyuha";
/// Menu ids that carry a display and a layout: `assign␟<display>␟<layout or empty>`.
const SEPARATOR: char = '\u{1f}';

fn menu(app: &Shared) -> tauri::Result<Menu<Wry>> {
    let handle = &app.handle;
    let mut menu = MenuBuilder::new(handle);
    let plain = |id: &str, text: &str, enabled: bool| MenuItemBuilder::with_id(id, text).enabled(enabled).build(handle);
    let check = |id: &str, text: &str, on: bool| CheckMenuItemBuilder::with_id(id, text).checked(on).build(handle);

    if app.needs_permission.load(Ordering::Relaxed) {
        menu = menu.item(&plain("grant", "Grant Accessibility Access\u{2026}", true)?).separator();
    }
    // Copies, not guards: building an item calls into Tauri, and no lock is
    // held across that (see `refresh`).
    let unsupported = app.unsupported.lock().unwrap().clone();
    if let Some(why) = unsupported.as_deref() {
        menu = menu.item(&plain("unsupported", why, false)?).separator();
    }

    // Each display has its own layout: one submenu apiece.
    let library = app.library();
    let screens = app.screens.lock().unwrap().clone();
    for screen in &screens {
        let current = library.layout_for(&screen.id, Some(&model(screen)));
        let title = format!("{}: {}", screen.name, current.map(|l| l.name.as_str()).unwrap_or("Unassigned"));
        let mut submenu = SubmenuBuilder::new(handle, title);
        for layout in &library.layouts {
            let id = format!("assign{SEPARATOR}{}{SEPARATOR}{}", screen.id, layout.id);
            submenu = submenu.item(&check(&id, &layout.name, current.map(|l| &l.id) == Some(&layout.id))?);
        }
        let id = format!("assign{SEPARATOR}{}{SEPARATOR}", screen.id);
        submenu = submenu.separator().item(&check(&id, "Unassigned", current.is_none())?);
        menu = menu.item(&submenu.build()?);
    }

    let signed_in = app.signed_in.load(Ordering::Relaxed);
    menu = menu
        .item(&plain("edit", "Edit Layouts\u{2026}", true)?)
        .item(&plain("account", if signed_in { "Account (Syncing Layouts)\u{2026}" } else { "Account\u{2026}" }, true)?)
        .separator()
        .item(&check("enabled", "Enabled", app.enabled())?)
        .item(&check("autostart", "Launch at Login", handle.autolaunch().is_enabled().unwrap_or(false))?)
        .separator()
        .item(&plain("version", &format!("Version {}", handle.package_info().version), false)?);
    let update = app.update.lock().unwrap().clone();
    menu = match update {
        update::State { installing: true, .. } => menu.item(&plain("updating", "Updating\u{2026}", false)?),
        update::State { available: Some(version), .. } => menu.item(&plain("update", &format!("Update to {version}"), true)?),
        update::State { checking: true, .. } => menu.item(&plain("checking", "Checking for Updates\u{2026}", false)?),
        _ => menu.item(&plain("check", "Check for Updates\u{2026}", true)?),
    };
    menu.item(&plain("quit", "Quit Vyuha", true)?).build()
}

/// Rebuilds the menu: the layouts change in the editor, displays come and
/// go, and the account signs in and out. Always on the main thread, which
/// owns the menu: built from another thread (a sync), each item waits for
/// the main thread, and a lock held meanwhile froze the app when the main
/// thread wanted it too.
pub fn refresh(app: &Shared) {
    let handle = app.handle.clone();
    let _ = app.handle.run_on_main_thread(move || {
        let Some(app) = handle.try_state::<App>() else { return };
        if let (Some(tray), Ok(menu)) = (handle.tray_by_id(TRAY), menu(&app)) {
            let _ = tray.set_menu(Some(menu));
        }
    });
}

fn chosen(app: &App, id: &str) {
    match id {
        "edit" => open_editor(app, ""),
        "account" => open_editor(app, "account"),
        "grant" => {
            app.desktop_prompt();
        }
        "enabled" => {
            let mut settings = app.settings.lock().unwrap();
            settings.enabled = !settings.enabled;
            settings.save(&app.dir);
        }
        "autostart" => {
            let launcher = app.handle.autolaunch();
            let result = if launcher.is_enabled().unwrap_or(false) { launcher.disable() } else { launcher.enable() };
            if let Err(error) = result {
                update::tell(app, "Could not change Launch at Login", &error.to_string());
            }
        }
        "check" => update::check(app.clone(), true),
        "update" => update::install(app.clone()),
        "quit" => app.handle.exit(0),
        _ => {
            let mut parts = id.split(SEPARATOR);
            if let (Some("assign"), Some(display), Some(layout)) = (parts.next(), parts.next(), parts.next()) {
                let model = app.screens.lock().unwrap().iter().find(|s| s.id == display).map(model);
                app.change(true, |library| {
                    if layout.is_empty() {
                        library.unassign(display, model.as_deref());
                    } else {
                        library.assign(layout, display, model.as_deref());
                    }
                });
            }
        }
    }
    refresh(app);
}

pub fn create(app: &App) -> tauri::Result<()> {
    let handler = app.clone();
    // A template image in the macOS menu bar, which tints it; elsewhere the app's own icon.
    #[cfg(target_os = "macos")]
    let builder = TrayIconBuilder::with_id(TRAY).icon_templated(Image::from_bytes(include_bytes!("../icons/tray.png"))?);
    #[cfg(not(target_os = "macos"))]
    let builder = TrayIconBuilder::with_id(TRAY).icon(Image::from_bytes(include_bytes!("../icons/32x32.png"))?);
    builder
        .tooltip("Vyuha")
        .menu(&menu(app)?)
        .show_menu_on_left_click(true)
        .on_menu_event(move |_, event| chosen(&handler, event.id().as_ref()))
        .build(&app.handle)?;
    Ok(())
}

impl Shared {
    /// Asks the system for its permission prompt, and opens the page of
    /// System Settings where the grant is made.
    fn desktop_prompt(&self) {
        use vyuha_platform::Desktop;
        self.desktop.trusted(true);
        #[cfg(target_os = "macos")]
        {
            use tauri_plugin_opener::OpenerExt;
            let _ = self.handle.opener().open_url("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility", None::<&str>);
        }
        let _ = self.handle.get_webview_window("editor");
    }
}
