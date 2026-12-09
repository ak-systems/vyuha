//! Launch at Login. On macOS the app itself is the login item
//! (`SMAppService.mainApp`), as the Swift app registered it: a Mac moving
//! from that app keeps its setting, and Login Items lists Vyuha once.
//! Elsewhere the autostart plugin's entry.
use tauri::AppHandle;

#[cfg(target_os = "macos")]
mod imp {
    use smappservice_rs::{AppService, ServiceStatus, ServiceType};
    use tauri::AppHandle;
    use tauri_plugin_autostart::ManagerExt;

    fn service() -> AppService {
        AppService::new(ServiceType::MainApp)
    }

    pub fn is_enabled(_: &AppHandle) -> bool {
        service().status() == ServiceStatus::Enabled
    }

    pub fn set(_: &AppHandle, on: bool) -> Result<(), String> {
        let service = service();
        if on { service.register() } else { service.unregister() }.map_err(|e| e.to_string())
    }

    /// 0.11 wrote a LaunchAgent instead, which would start a second copy
    /// beside the login item: it is replaced by the login item, and kept if
    /// that cannot be registered.
    pub fn migrate(handle: &AppHandle) {
        let agent = handle.autolaunch();
        if agent.is_enabled().unwrap_or(false) && (is_enabled(handle) || service().register().is_ok()) {
            let _ = agent.disable();
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use tauri::AppHandle;
    use tauri_plugin_autostart::ManagerExt;

    pub fn is_enabled(handle: &AppHandle) -> bool {
        handle.autolaunch().is_enabled().unwrap_or(false)
    }

    pub fn set(handle: &AppHandle, on: bool) -> Result<(), String> {
        let launcher = handle.autolaunch();
        if on { launcher.enable() } else { launcher.disable() }.map_err(|e| e.to_string())
    }

    pub fn migrate(_: &AppHandle) {}
}

/// Whether the app starts at login.
pub fn is_enabled(handle: &AppHandle) -> bool {
    imp::is_enabled(handle)
}

/// Starts the app at login, or stops doing so.
pub fn set(handle: &AppHandle, on: bool) -> Result<(), String> {
    imp::set(handle, on)
}

/// Moves an earlier version's way of starting at login to this one's.
pub fn migrate(handle: &AppHandle) {
    imp::migrate(handle)
}
