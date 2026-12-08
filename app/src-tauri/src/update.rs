//! Finds out whether a later release exists, and installs it: the release's
//! signed update for this system, checked against the key built into the app.
use crate::{tray, App, Shared};
use std::time::Duration;
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons};
use tauri_plugin_updater::UpdaterExt;

#[derive(Clone, Debug, Default)]
pub struct State {
    /// The later version the last check found, if any.
    pub available: Option<String>,
    pub checking: bool,
    pub installing: bool,
}

pub fn tell(app: &Shared, message: &str, detail: &str) {
    app.handle.dialog().message(detail).title(message).show(|_| {});
}

fn set(app: &Shared, change: impl FnOnce(&mut State)) {
    change(&mut app.update.lock().unwrap());
    tray::refresh(app);
}

/// Looks for a later release. Quietly, unless the user asked.
pub fn check(app: App, asked: bool) {
    if std::mem::replace(&mut app.update.lock().unwrap().checking, true) {
        return;
    }
    tray::refresh(&app);
    tauri::async_runtime::spawn(async move {
        let found = match app.handle.updater() {
            Ok(updater) => updater.check().await.map(|update| update.map(|u| u.version)).map_err(|e| e.to_string()),
            Err(error) => Err(error.to_string()),
        };
        set(&app, |state| {
            state.checking = false;
            if let Ok(found) = &found {
                state.available = found.clone();
            }
        });
        if !asked {
            return;
        }
        let version = app.handle.package_info().version.to_string();
        match found {
            Ok(None) => tell(&app, "Vyuha is up to date", &format!("Version {version} is the latest.")),
            Ok(Some(later)) => {
                let installer = app.clone();
                app.handle
                    .dialog()
                    .message(format!("You have {version}."))
                    .title(format!("Vyuha {later} is available"))
                    .buttons(MessageDialogButtons::OkCancelCustom("Update".into(), "Later".into()))
                    .show(move |update| {
                        if update {
                            install(installer);
                        }
                    });
            }
            Err(reason) => tell(&app, "Could not check for updates", &reason),
        }
    });
}

/// Downloads the update, checks its signature, puts it in place of this
/// copy, and restarts into it.
pub fn install(app: App) {
    if std::mem::replace(&mut app.update.lock().unwrap().installing, true) {
        return;
    }
    tray::refresh(&app);
    tauri::async_runtime::spawn(async move {
        let result = async {
            let update = app.handle.updater().map_err(|e| e.to_string())?.check().await.map_err(|e| e.to_string())?;
            match update {
                Some(update) => update.download_and_install(|_, _| {}, || {}).await.map_err(|e| e.to_string()),
                None => Err("There is no later version any more.".to_string()),
            }
        }
        .await;
        match result {
            // Nothing to say: the app restarts into the new copy.
            Ok(()) => app.handle.restart(),
            Err(reason) => {
                set(&app, |state| state.installing = false);
                tell(&app, "Could not update Vyuha", &reason);
            }
        }
    });
}

/// Now and once a day: the menu then offers the update.
pub fn start(app: App) {
    std::thread::spawn(move || loop {
        check(app.clone(), false);
        std::thread::sleep(Duration::from_secs(24 * 60 * 60));
    });
}
