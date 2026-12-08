//! Keeps this computer's layouts and the account's copy on the sync server
//! the same. Each sync reads the server's copy, merges it with the local one
//! against what the two last agreed on (`Library::merged`), and writes the
//! result wherever it differs. Without a server, signed out or out of reach,
//! the app goes on with its local copy.
use crate::account::{self, under, Account, Error};
use crate::state::write_atomically;
use reqwest::{Method, Url};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::Path;
use vyuha_core::Library;

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "state", rename_all = "lowercase")]
pub enum Status {
    Off,
    Syncing,
    /// When, in seconds since 1970.
    Synced { at: f64 },
    Failed { detail: String },
    /// The account's copy is not something this version can read. It is left
    /// alone until the user chooses to replace it.
    Unreadable { detail: String },
}

/// What this computer and the server last agreed on, and for which server:
/// the base of the next merge.
#[derive(Serialize, Deserialize)]
struct Agreed {
    server: String,
    version: u64,
    library: Value,
}

/// The server as the Swift app writes it, which shares the file: no trailing
/// slash, where `Url` gives a bare host one. A mismatch drops the base, and
/// the next sync adds the two libraries together, bringing back deletions.
fn server_name(server: &str) -> &str {
    server.trim_end_matches('/')
}

fn agreed(file: &Path, server: &Url) -> Option<Library> {
    let agreed: Agreed = serde_json::from_slice(&std::fs::read(file).ok()?).ok()?;
    (server_name(&agreed.server) == server_name(server.as_str())).then(|| Library::from_value(agreed.library).ok()).flatten()
}

fn remember(file: &Path, server: &Url, version: u64, library: &Library) {
    let agreed = Agreed { server: server_name(server.as_str()).to_string(), version, library: library.to_value() };
    if let (Some(dir), Ok(data)) = (file.parent(), serde_json::to_vec(&agreed)) {
        let _ = std::fs::create_dir_all(dir);
        write_atomically(file, &data);
    }
}

/// Signing out forgets what was agreed, so the next sign-in, perhaps as
/// someone else, starts by adding the two libraries together.
pub fn forget(file: &Path) {
    let _ = std::fs::remove_file(file);
}

enum Reply {
    Found { version: u64, document: Value },
    None,
    Stale,
}

pub enum Failure {
    Unreadable(String),
    Account(Error),
}

impl From<Error> for Failure {
    fn from(error: Error) -> Failure {
        Failure::Account(error)
    }
}

/// The library inside a profile document.
pub fn read(document: &Value) -> Result<Library, Failure> {
    if document.get("schema").and_then(Value::as_i64).unwrap_or(0) != 1 {
        return Err(Failure::Unreadable("The layouts kept for this account were saved by a newer Vyuha. Update this one.".into()));
    }
    document.get("library").cloned().and_then(|library| Library::from_value(library).ok()).ok_or_else(|| Failure::Unreadable("The layouts kept for this account cannot be read.".into()))
}

pub fn document(library: &Library) -> Value {
    json!({ "document": { "schema": 1, "library": library.to_value() } })
}

/// What tells the server which computer is syncing, so the account can show
/// which ones have the latest layouts.
pub struct Device {
    pub id: String,
    pub name: String,
    pub app: String,
}

/// Everything but letters and digits percent-encoded, so any name survives a header.
pub fn header_safe(name: &str) -> String {
    name.bytes().map(|b| if b.is_ascii_alphanumeric() { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// One request to the profile. A refused token is renewed once.
async fn send(http: &reqwest::Client, account: &mut Account, device: &Device, server: &Url, method: Method, body: Option<&Library>, condition: Option<(&str, String)>) -> Result<Reply, Error> {
    for attempt in 0..2 {
        let token = account.access_token(attempt > 0).await?;
        let mut request = http
            .request(method.clone(), under(server, "v1/profile"))
            .bearer_auth(token)
            .header("X-Vyuha-Device", device.id.to_lowercase())
            .header("X-Vyuha-Device-Name", header_safe(&device.name))
            .header("X-Vyuha-App", &device.app);
        if let Some((name, value)) = &condition {
            request = request.header(*name, value);
        }
        if let Some(library) = body {
            request = request.json(&document(library));
        }
        let response = request.send().await.map_err(|e| Error::Server(format!("The sync server could not be reached: {}", account::plain(&e))))?;
        match response.status().as_u16() {
            200 => {
                let reply: Value = response.json().await.unwrap_or(Value::Null);
                return match (reply["version"].as_u64(), reply.get("document").filter(|d| d.is_object())) {
                    (Some(version), Some(document)) => Ok(Reply::Found { version, document: document.clone() }),
                    _ => Err(Error::Server("The sync server's answer made no sense.".into())),
                };
            }
            404 => return Ok(Reply::None),
            412 => return Ok(Reply::Stale),
            401 => continue,
            status => return Err(Error::Server(format!("The sync server answered with status {status}."))),
        }
    }
    Err(Error::Server("The sync server did not accept this sign-in.".into()))
}

/// How a sync reads and replaces this computer's library.
pub trait Local {
    fn library(&self) -> Library;
    fn replace(&self, merged: Library);
}

/// One sync. With `replacing`, this computer's layouts are put in place of
/// whatever the account holds, readable or not.
pub async fn exchange(account: &mut Account, device: &Device, local: &impl Local, file: &Path, replacing: bool) -> Result<(), Failure> {
    let server = account.server.clone().ok_or(Error::SignedOut)?;
    let http = account::client();
    let base = agreed(file, &server);
    for _ in 0..4 {
        match send(&http, account, device, &server, Method::GET, None, None).await? {
            Reply::Stale => continue,
            Reply::None => {
                let mine = local.library();
                if let Reply::Found { version, .. } = send(&http, account, device, &server, Method::PUT, Some(&mine), Some(("If-None-Match", "*".into()))).await? {
                    remember(file, &server, version, &mine);
                    return Ok(());
                }
            }
            Reply::Found { version, document } => {
                let mine = local.library();
                let merged = if replacing {
                    mine.clone()
                } else {
                    let remote = read(&document)?;
                    let merged = Library::merged(base.as_ref(), &mine, &remote);
                    if merged == remote {
                        if merged != mine {
                            local.replace(merged.clone());
                        }
                        remember(file, &server, version, &merged);
                        return Ok(());
                    }
                    merged
                };
                if let Reply::Found { version: written, .. } = send(&http, account, device, &server, Method::PUT, Some(&merged), Some(("If-Match", format!("\"{version}\"")))).await? {
                    if merged != local.library() {
                        local.replace(merged.clone());
                    }
                    remember(file, &server, written, &merged);
                    return Ok(());
                }
                // Another computer wrote first: read again.
            }
        }
    }
    Err(Error::Server("The layouts kept changing elsewhere; they will sync on the next try.".into()).into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_document_from_a_newer_version_is_left_alone() {
        let library = Library::standard();
        assert!(read(&document(&library)["document"]).ok() == Some(library.clone()));
        assert!(matches!(read(&json!({"schema": 2, "library": library.to_value()})), Err(Failure::Unreadable(_))));
        assert!(matches!(read(&json!({"schema": 1, "library": {"layouts": []}})), Err(Failure::Unreadable(_))));
    }

    #[test]
    fn the_base_is_shared_with_the_swift_app() {
        let dir = std::env::temp_dir().join(format!("vyuha-sync-test-{}", std::process::id()));
        let file = dir.join("sync.json");
        let library = Library::standard();
        let server = Url::parse("https://sync.example").unwrap();
        // As the Swift app writes it, and as 0.11.0 did.
        for written in ["https://sync.example", "https://sync.example/"] {
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(&file, json!({"server": written, "version": 3, "library": library.to_value()}).to_string()).unwrap();
            assert!(agreed(&file, &server) == Some(library.clone()), "{written}");
        }
        remember(&file, &server, 4, &library);
        let stored: Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
        assert_eq!(stored["server"], "https://sync.example");
        assert!(agreed(&file, &Url::parse("https://other.example").unwrap()).is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_computer_s_name_survives_a_header() {
        assert_eq!(header_safe("Sam\u{2019}s Mac 2"), "Sam%E2%80%99s%20Mac%202");
    }
}
