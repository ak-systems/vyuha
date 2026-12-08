//! What the app keeps on disk: the layouts, and a few settings.
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use vyuha_core::{Adoption, Library};

/// The saved layouts, in `layouts.json` in the app's folder.
pub struct Store {
    pub library: Library,
    path: PathBuf,
    /// What the displays connected at launch are given, once.
    pub adoption: Adoption,
}

impl Store {
    pub fn load(dir: &Path) -> Store {
        let path = dir.join("layouts.json");
        let Ok(data) = std::fs::read(&path) else {
            return Store { library: Library::standard(), path, adoption: Adoption::Suggested };
        };
        match Library::from_slice(&data) {
            Ok(library) => {
                // A file from before displays had their own layouts.
                let old = serde_json::from_slice::<serde_json::Value>(&data).map(|v| v.get("monitors").is_none()).unwrap_or(false);
                Store { library, path, adoption: if old { Adoption::Active } else { Adoption::None } }
            }
            Err(_) => {
                // Unreadable, perhaps hand-edited: set it aside rather than
                // overwrite someone's layouts with the defaults.
                let _ = std::fs::rename(&path, dir.join("layouts.invalid.json"));
                Store { library: Library::standard(), path, adoption: Adoption::None }
            }
        }
    }

    pub fn save(&self) {
        if let Some(dir) = self.path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        write_atomically(&self.path, self.library.encoded().as_bytes());
    }
}

/// A whole file or none of it: written beside the target, then moved over it.
pub fn write_atomically(path: &Path, data: &[u8]) {
    let temporary = path.with_extension("tmp");
    if std::fs::write(&temporary, data).is_ok() && std::fs::rename(&temporary, path).is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Settings {
    /// The sync server's address, once the user has given one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub server: Option<String>,
    /// Made once for this installation; names this computer to the server.
    #[serde(default, rename = "deviceId")]
    pub device_id: String,
    #[serde(default = "yes")]
    pub enabled: bool,
}

fn yes() -> bool {
    true
}

impl Settings {
    pub fn load(dir: &Path) -> Settings {
        let path = dir.join("settings.json");
        let mut settings = match std::fs::read(&path).ok().and_then(|data| serde_json::from_slice::<Settings>(&data).ok()) {
            Some(settings) => settings,
            None => {
                let mut fresh = Settings { enabled: true, ..Settings::default() };
                fresh.adopt_earlier();
                fresh
            }
        };
        if settings.device_id.is_empty() {
            settings.device_id = vyuha_core::new_id();
            settings.save(dir);
        }
        settings
    }

    pub fn save(&self, dir: &Path) {
        let _ = std::fs::create_dir_all(dir);
        if let Ok(data) = serde_json::to_vec_pretty(self) {
            write_atomically(&dir.join("settings.json"), &data);
        }
    }

    /// The version of the app before this one kept these two in the macOS
    /// defaults: carry them over, so the computer keeps its identity and its
    /// account.
    fn adopt_earlier(&mut self) {
        #[cfg(target_os = "macos")]
        {
            let read = |key: &str| {
                let output = std::process::Command::new("/usr/bin/defaults").args(["read", "systems.ak.vyuha", key]).output().ok()?;
                let text = String::from_utf8(output.stdout).ok()?.trim().to_string();
                (output.status.success() && !text.is_empty()).then_some(text)
            };
            self.server = read("syncServer");
            self.device_id = read("deviceID").unwrap_or_default();
        }
    }
}

/// This computer's name, as its user knows it.
pub fn computer_name() -> String {
    #[cfg(target_os = "macos")]
    {
        if let Ok(output) = std::process::Command::new("/usr/sbin/scutil").args(["--get", "ComputerName"]).output() {
            let name = String::from_utf8_lossy(&output.stdout).trim().to_string();
            if output.status.success() && !name.is_empty() {
                return name;
            }
        }
    }
    for key in ["COMPUTERNAME", "HOSTNAME"] {
        if let Ok(name) = std::env::var(key) {
            if !name.is_empty() {
                return name;
            }
        }
    }
    std::fs::read_to_string("/etc/hostname").map(|s| s.trim().to_string()).ok().filter(|s| !s.is_empty()).unwrap_or_else(|| "Computer".into())
}
