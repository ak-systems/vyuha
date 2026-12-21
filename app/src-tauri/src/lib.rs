//! Vyuha: a tray app that snaps dragged windows to the zones of a layout.
//! The layout engine is `vyuha-core`, the window system `vyuha-platform`;
//! this crate is the app around them: the tray menu, the zones drawn during
//! a drag, the editor window, the account and its sync, and updates.
mod account;
mod login;
mod snap;
mod state;
mod sync;
mod tray;
mod update;

use account::Account;
use serde_json::{json, Value};
use state::{Settings, Store};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use sync::Status;
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};
use tokio::sync::mpsc;
use vyuha_core::{apple_seconds, model_name, Adoption, Library, Seen};
use vyuha_platform::{Desktop, Screen, System, Tracker};

pub enum Kick {
    Now,
    /// Once the changes pause.
    Soon,
    /// Put this computer's layouts in place of the account's.
    Replace,
}

pub struct Shared {
    pub handle: AppHandle,
    pub dir: PathBuf,
    pub desktop: Arc<System>,
    pub store: Mutex<Store>,
    pub settings: Mutex<Settings>,
    pub account: tokio::sync::Mutex<Account>,
    /// What the menu and the window show of the account, without waiting on it.
    pub signed_in: AtomicBool,
    pub signing_in: AtomicBool,
    pub account_name: Mutex<Option<String>>,
    pub status: Mutex<Status>,
    /// The screens as last read, for the mouse handler.
    pub screens: Mutex<Vec<Screen>>,
    pub needs_permission: AtomicBool,
    /// Why windows cannot be snapped here, when the system offers no way to.
    pub unsupported: Mutex<Option<String>>,
    pub update: Mutex<update::State>,
    kick: mpsc::UnboundedSender<Kick>,
}

pub type App = Arc<Shared>;

fn seen(screen: &Screen) -> Seen {
    Seen {
        id: screen.id.clone(),
        name: screen.name.clone(),
        width: screen.frame.width / screen.units_per_point,
        height: screen.frame.height / screen.units_per_point,
        scale: screen.scale,
    }
}

/// A screen's make and resolution, which stands in for a monitor with no
/// layout of its own.
pub fn model(screen: &Screen) -> String {
    let seen = seen(screen);
    model_name(&seen.name, seen.width, seen.height, seen.scale)
}

impl Shared {
    pub fn library(&self) -> Library {
        self.store.lock().unwrap().library.clone()
    }

    pub fn enabled(&self) -> bool {
        self.settings.lock().unwrap().enabled
    }

    /// Changes the library. A change that leaves it invalid is refused.
    /// Saved at once, shown in the menu and the editor, and (with `sync`)
    /// sent to the account once the changes pause.
    pub fn change(&self, sync: bool, change: impl FnOnce(&mut Library)) -> bool {
        self.change_from(sync, false, change)
    }

    /// `editor`: the change is the editor window's own, which already shows
    /// it, so it is not sent back there.
    fn change_from(&self, sync: bool, editor: bool, change: impl FnOnce(&mut Library)) -> bool {
        let library = {
            let mut store = self.store.lock().unwrap();
            let mut next = store.library.clone();
            change(&mut next);
            if next == store.library || !next.is_valid() {
                return false;
            }
            store.library = next;
            store.save();
            store.library.clone()
        };
        if !editor {
            let _ = self.handle.emit("library", library.to_value());
        }
        tray::refresh(self);
        if sync {
            self.kick(Kick::Soon);
        }
        true
    }

    pub fn kick(&self, kick: Kick) {
        let _ = self.kick.send(kick);
    }

    /// Reads the connected screens and records them in the history of
    /// monitors. On the main thread.
    pub fn note_screens(&self) {
        let screens = self.desktop.screens();
        if screens.is_empty() {
            return;
        }
        let changed = *self.screens.lock().unwrap() != screens;
        *self.screens.lock().unwrap() = screens.clone();
        let adoption = std::mem::replace(&mut self.store.lock().unwrap().adoption, Adoption::None);
        let seen: Vec<Seen> = screens.iter().map(seen).collect();
        let computer = state::computer_name();
        self.change(true, |library| {
            library.note(&seen, Some(&computer), apple_seconds(), adoption);
        });
        if changed {
            self.announce(); // the menu, and the editor, which offers only the connected screens
        }
    }

    pub fn set_status(&self, status: Status) {
        *self.status.lock().unwrap() = status;
        self.announce();
    }

    /// Tells the menu and the window that the account, its sync or the
    /// connected screens changed.
    pub fn announce(&self) {
        let _ = self.handle.emit("account", ());
        tray::refresh(self);
    }

    fn sync_file(&self) -> PathBuf {
        self.dir.join("sync.json")
    }

    /// What the editor window shows.
    fn snapshot(&self) -> Value {
        let screens: Vec<Value> = self.screens.lock().unwrap().iter().map(|s| json!({ "id": s.id, "name": s.name })).collect();
        json!({
            "library": self.library().to_value(),
            "version": self.handle.package_info().version.to_string(),
            "screens": screens,
            "account": {
                "server": self.settings.lock().unwrap().server,
                "signedIn": self.signed_in.load(Ordering::Relaxed),
                "signingIn": self.signing_in.load(Ordering::Relaxed),
                "name": *self.account_name.lock().unwrap(),
            },
            "sync": *self.status.lock().unwrap(),
            "needsPermission": self.needs_permission.load(Ordering::Relaxed),
            "unsupported": *self.unsupported.lock().unwrap(),
        })
    }

    fn reflect(&self, account: &Account) {
        self.signed_in.store(account.is_signed_in(), Ordering::Relaxed);
        *self.account_name.lock().unwrap() = account.tokens.as_ref().and_then(|t| t.name.clone());
    }
}

struct LocalStore<'a>(&'a Shared);

impl sync::Local for LocalStore<'_> {
    fn library(&self) -> Library {
        self.0.library()
    }

    fn replace(&self, merged: Library) {
        self.0.change(false, |library| *library = merged);
    }
}

async fn sync_once(app: &Shared, replacing: bool) {
    let mut account = app.account.lock().await;
    if !account.is_signed_in() || account.server.is_none() {
        app.reflect(&account);
        return app.set_status(Status::Off);
    }
    app.set_status(Status::Syncing);
    let device = sync::Device { id: app.settings.lock().unwrap().device_id.clone(), name: state::computer_name(), app: app.handle.package_info().version.to_string() };
    let result = sync::exchange(&mut account, &device, &LocalStore(app), &app.sync_file(), replacing).await;
    app.reflect(&account);
    app.set_status(match result {
        Ok(()) => Status::Synced { at: apple_seconds() + 978_307_200.0 },
        Err(sync::Failure::Unreadable(detail)) => Status::Unreadable { detail },
        Err(sync::Failure::Account(account::Error::SignedOut)) => Status::Off,
        Err(sync::Failure::Account(error)) => Status::Failed { detail: error.to_string() },
    });
}

/// Syncs at launch, after each change (once the changes pause), when asked,
/// and every few minutes for changes made elsewhere.
async fn sync_loop(app: App, mut kicks: mpsc::UnboundedReceiver<Kick>) {
    let mut every = tokio::time::interval(Duration::from_secs(300));
    loop {
        let mut replacing = false;
        tokio::select! {
            _ = every.tick() => {}
            kick = kicks.recv() => match kick {
                None => return,
                Some(Kick::Now) => {}
                Some(Kick::Replace) => replacing = true,
                Some(Kick::Soon) => tokio::time::sleep(Duration::from_secs(2)).await,
            }
        }
        while let Ok(kick) = kicks.try_recv() {
            replacing |= matches!(kick, Kick::Replace);
        }
        sync_once(&app, replacing).await;
    }
}

// What the editor window may ask.

#[tauri::command]
fn snapshot(app: tauri::State<'_, App>) -> Value {
    app.snapshot()
}

#[tauri::command]
fn set_library(app: tauri::State<'_, App>, library: Value) -> Result<(), String> {
    let next = Library::from_value(library).map_err(|e| e.to_string())?;
    app.change_from(true, true, |library| *library = next);
    Ok(())
}

#[tauri::command]
async fn set_server(app: tauri::State<'_, App>, address: String) -> Result<(), String> {
    let mut account = app.account.lock().await;
    let before = account.server.clone();
    let server = account.set_server(&address).map_err(|e| e.to_string())?;
    if account.server != before {
        sync::forget(&app.sync_file());
    }
    {
        let mut settings = app.settings.lock().unwrap();
        settings.server = server;
        settings.save(&app.dir);
    }
    app.reflect(&account);
    drop(account);
    app.announce();
    app.kick(Kick::Now);
    Ok(())
}

#[tauri::command]
async fn sign_in(app: tauri::State<'_, App>) -> Result<(), String> {
    if app.signing_in.swap(true, Ordering::SeqCst) {
        return Ok(());
    }
    app.announce();
    let result = {
        let mut account = app.account.lock().await;
        let handle = app.handle.clone();
        let result = account.sign_in(|url| {
            use tauri_plugin_opener::OpenerExt;
            let _ = handle.opener().open_url(url, None::<&str>);
        })
        .await;
        app.reflect(&account);
        result
    };
    app.signing_in.store(false, Ordering::SeqCst);
    app.announce();
    app.kick(Kick::Now);
    result.map_err(|e| e.to_string())
}

#[tauri::command]
async fn sign_out(app: tauri::State<'_, App>) -> Result<(), String> {
    let mut account = app.account.lock().await;
    account.sign_out();
    sync::forget(&app.sync_file());
    app.reflect(&account);
    drop(account);
    app.set_status(Status::Off);
    Ok(())
}

#[tauri::command]
fn sync_now(app: tauri::State<'_, App>, replace: bool) {
    app.kick(if replace { Kick::Replace } else { Kick::Now });
}

/// Opens the editor window at a page of it ("" or "account"), or brings it forward.
pub fn open_editor(app: &Shared, page: &str) {
    let handle = &app.handle;
    if let Some(window) = handle.get_webview_window("editor") {
        let _ = window.emit("navigate", page);
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let url = WebviewUrl::App(format!("index.html#/{page}").into());
    // The page fills the window and never scrolls: no smaller than the editor needs (`.vy-fill` in ui/src/styles.css).
    if let Ok(window) = WebviewWindowBuilder::new(handle, "editor", url).title("Vyuha").inner_size(1180.0, 800.0).min_inner_size(960.0, 700.0).build() {
        let _ = window.set_focus();
    }
    app.kick(Kick::Now); // changes made on another computer, before editing here
}

/// Starts watching the mouse once the system allows it; asks again every
/// second until then. Runs on the main thread.
fn start_when_trusted(app: App) {
    let trusted = app.desktop.trusted(false);
    if trusted {
        let tracker = Mutex::new(Tracker::new(app.desktop.clone(), snap::Snap::new(app.clone())));
        let watching = app.clone();
        let started = app.desktop.watch(Box::new(move |input| {
            // A handler that is somehow re-entered lets the event pass.
            let Ok(mut tracker) = tracker.try_lock() else { return false };
            tracker.enabled = watching.enabled();
            tracker.handle(input)
        }));
        app.needs_permission.store(false, Ordering::Relaxed);
        *app.unsupported.lock().unwrap() = started.err();
        return app.announce();
    }
    app.needs_permission.store(true, Ordering::Relaxed);
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(1));
        let handle = app.handle.clone();
        let _ = handle.run_on_main_thread(move || start_when_trusted(app));
    });
}

/// The menu-bar item Cmd+Q runs while the editor is in front.
#[cfg(target_os = "macos")]
const CLOSE_EDITOR: &str = "close-editor";

/// macOS's menu bar while the editor is in front: Tauri's default with Cmd+Q
/// closing the editor instead of quitting, as Vyuha lives in the menu bar and
/// quits from there. Elsewhere a window has no menu bar.
fn menu_bar(builder: tauri::Builder<tauri::Wry>) -> tauri::Builder<tauri::Wry> {
    #[cfg(target_os = "macos")]
    return builder
        .menu(|handle| {
            use tauri::menu::{AboutMetadata, MenuBuilder, MenuItemBuilder, SubmenuBuilder};
            let info = handle.package_info();
            let about = AboutMetadata { name: Some(info.name.clone()), version: Some(info.version.to_string()), ..Default::default() };
            let close = MenuItemBuilder::with_id(CLOSE_EDITOR, "Close Editor").accelerator("CmdOrCtrl+Q").build(handle)?;
            let app = SubmenuBuilder::new(handle, &info.name)
                .about(Some(about))
                .separator()
                .services()
                .separator()
                .hide()
                .hide_others()
                .separator()
                .item(&close)
                .build()?;
            let edit = SubmenuBuilder::new(handle, "Edit").undo().redo().separator().cut().copy().paste().select_all().build()?;
            let window = SubmenuBuilder::new(handle, "Window").minimize().maximize().separator().close_window().build()?;
            MenuBuilder::new(handle).items(&[&app, &edit, &window]).build()
        })
        .on_menu_event(|handle, event| {
            if event.id().as_ref() == CLOSE_EDITOR {
                if let Some(window) = handle.get_webview_window("editor") {
                    let _ = window.close();
                }
            }
        });
    #[cfg(not(target_os = "macos"))]
    builder
}

pub fn run() {
    let built = menu_bar(tauri::Builder::default())
        .plugin(tauri_plugin_single_instance::init(|handle, _, _| {
            if let Some(app) = handle.try_state::<App>() {
                open_editor(&app, "");
            }
        }))
        .plugin(tauri_plugin_autostart::init(tauri_plugin_autostart::MacosLauncher::LaunchAgent, None))
        .plugin(tauri_plugin_updater::Builder::new().build())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .invoke_handler(tauri::generate_handler![snapshot, set_library, set_server, sign_in, sign_out, sync_now])
        .setup(|tauri_app| {
            #[cfg(target_os = "macos")]
            tauri_app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            let handle = tauri_app.handle().clone();
            let dir = handle.path().data_dir()?.join("Vyuha");
            let settings = Settings::load(&dir);
            let account = Account::new(settings.server.as_deref());
            let (kick, kicks) = mpsc::unbounded_channel();
            let app: App = Arc::new(Shared {
                handle: handle.clone(),
                desktop: Arc::new(System::new()),
                store: Mutex::new(Store::load(&dir)),
                signed_in: AtomicBool::new(account.is_signed_in()),
                signing_in: AtomicBool::new(false),
                account_name: Mutex::new(account.tokens.as_ref().and_then(|t| t.name.clone())),
                account: tokio::sync::Mutex::new(account),
                settings: Mutex::new(settings),
                status: Mutex::new(Status::Off),
                screens: Mutex::new(Vec::new()),
                needs_permission: AtomicBool::new(false),
                unsupported: Mutex::new(None),
                update: Mutex::new(update::State::default()),
                kick,
                dir,
            });
            handle.manage(app.clone());

            login::migrate(&handle); // before the menu shows the setting
            tray::create(&app)?;
            snap::create_overlay(&handle)?;
            app.note_screens();
            app.store.lock().unwrap().save(); // a new install gets its file now

            // Shows the system's prompt once; the mouse cannot be watched before the grant.
            app.desktop.trusted(true);
            start_when_trusted(app.clone());

            // Displays come and go: look every few seconds.
            let watcher = app.clone();
            std::thread::spawn(move || loop {
                std::thread::sleep(Duration::from_secs(5));
                let app = watcher.clone();
                let _ = watcher.handle.run_on_main_thread(move || app.note_screens());
            });

            tauri::async_runtime::spawn(sync_loop(app.clone(), kicks));
            update::start(app);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("Vyuha could not start");
    built.run(|_, event| {
        // A tray app: closing the editor window does not quit it.
        if let tauri::RunEvent::ExitRequested { api, code, .. } = event {
            if code.is_none() {
                api.prevent_exit();
            }
        }
    });
}
