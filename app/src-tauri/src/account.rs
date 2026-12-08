//! The signed-in account: an OpenID Connect sign-in in the browser
//! (authorization code with PKCE, back to a port on this computer), and the
//! tokens it yields. Nothing about any particular server is built in: the
//! user gives the sync server's address, and the server says where to sign in.
use base64::Engine;
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::Digest;
use std::collections::HashMap;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use vyuha_core::apple_seconds;

#[derive(Debug, Clone, PartialEq)]
pub enum Error {
    BadAddress,
    Server(String),
    SignIn(String),
    SignedOut,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::BadAddress => f.write_str("Enter the sync server's address, starting with https://"),
            Error::Server(detail) => f.write_str(detail),
            Error::SignIn(detail) => write!(f, "Sign-in did not finish: {detail}"),
            Error::SignedOut => f.write_str("Sign in again."),
        }
    }
}

/// As they are kept in the system's keychain, one item per server.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Tokens {
    pub access: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub refresh: Option<String>,
    /// Seconds since 2001-01-01T00:00:00Z.
    pub expires: f64,
    /// Who signed in, to show in the window. Never sent anywhere.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
}

/// Where sign-in happens, as the sync server describes it.
#[derive(Clone, Debug)]
struct ServerInfo {
    client_id: String,
    scope: String,
    redirect_uris: Vec<Url>,
    authorization: Url,
    token: Url,
}

const KEYCHAIN_SERVICE: &str = "systems.ak.vyuha.account";

fn entry(server: &Url) -> Option<keyring::Entry> {
    keyring::Entry::new(KEYCHAIN_SERVICE, server.host_str().unwrap_or(server.as_str())).ok()
}

fn load_tokens(server: &Url) -> Option<Tokens> {
    serde_json::from_str(&entry(server)?.get_password().ok()?).ok()
}

fn save_tokens(server: &Url, tokens: &Tokens) {
    if let (Some(entry), Ok(text)) = (entry(server), serde_json::to_string(tokens)) {
        let _ = entry.set_password(&text);
    }
}

fn delete_tokens(server: &Url) {
    if let Some(entry) = entry(server) {
        let _ = entry.delete_credential();
    }
}

fn local(url: &Url) -> bool {
    matches!(url.host_str(), Some("localhost") | Some("127.0.0.1"))
}

/// https, or http to this computer only (for a server under test).
pub fn address(text: &str) -> Option<Url> {
    let url = Url::parse(text.trim().trim_end_matches('/')).ok()?;
    if url.host_str().is_none_or(str::is_empty) || url.query().is_some() || url.fragment().is_some() {
        return None;
    }
    (url.scheme() == "https" || (url.scheme() == "http" && local(&url))).then_some(url)
}

/// As `address`, but a query is allowed.
fn endpoint(text: &str) -> Option<Url> {
    let url = Url::parse(text).ok()?;
    url.host_str()?;
    (url.scheme() == "https" || (url.scheme() == "http" && local(&url))).then_some(url)
}

/// `base` with `path` after it, whether or not `base` ends in a slash.
pub fn under(base: &Url, path: &str) -> Url {
    let mut url = base.clone();
    let joined = format!("{}/{}", base.path().trim_end_matches('/'), path);
    url.set_path(&joined);
    url
}

fn base64url(bytes: &[u8]) -> String {
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

fn random() -> String {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("the system's random numbers");
    base64url(&bytes)
}

/// The name inside an ID token, for display. The token came straight from
/// the sign-in server over TLS, so its signature is not checked.
fn name_in(id_token: &str) -> Option<String> {
    let payload = id_token.split('.').nth(1)?;
    let claims: Value = serde_json::from_slice(&base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(payload.trim_end_matches('=')).ok()?).ok()?;
    ["name", "preferred_username", "email"].iter().find_map(|key| claims.get(key)?.as_str().map(str::to_string))
}

pub fn client() -> reqwest::Client {
    reqwest::Client::builder().timeout(Duration::from_secs(20)).user_agent("Vyuha").build().expect("an HTTP client")
}

async fn object(http: &reqwest::Client, url: Url, what: &str) -> Result<Value, Error> {
    let response = http.get(url).send().await.map_err(|e| Error::Server(format!("{what} could not be reached: {}", plain(&e))))?;
    let status = response.status();
    match response.json::<Value>().await {
        Ok(value) if status.as_u16() == 200 && value.is_object() => Ok(value),
        _ => Err(Error::Server(format!("{what} answered with status {}.", status.as_u16()))),
    }
}

/// An error from the HTTP client without the address it was for.
pub fn plain(error: &reqwest::Error) -> String {
    if error.is_timeout() {
        "it took too long to answer".into()
    } else if error.is_connect() {
        "no connection could be made".into()
    } else {
        "the request failed".into()
    }
}

pub struct Account {
    pub server: Option<Url>,
    pub tokens: Option<Tokens>,
    info: Option<ServerInfo>,
    http: reqwest::Client,
}

impl Account {
    pub fn new(server: Option<&str>) -> Account {
        let server = server.and_then(address);
        let tokens = server.as_ref().and_then(load_tokens);
        Account { server, tokens, info: None, http: client() }
    }

    pub fn is_signed_in(&self) -> bool {
        self.tokens.is_some()
    }

    /// Changing the server signs out of the old one. Returns the address to
    /// remember, `None` for no server.
    pub fn set_server(&mut self, text: &str) -> Result<Option<String>, Error> {
        if text.trim().is_empty() {
            self.sign_out();
            self.server = None;
            return Ok(None);
        }
        let url = address(text).ok_or(Error::BadAddress)?;
        if Some(&url) != self.server.as_ref() {
            self.sign_out();
            self.tokens = load_tokens(&url);
            self.server = Some(url);
            self.info = None;
        }
        Ok(self.server.as_ref().map(|u| u.as_str().trim_end_matches('/').to_string()))
    }

    pub fn sign_out(&mut self) {
        if let Some(server) = &self.server {
            delete_tokens(server);
        }
        self.tokens = None;
    }

    /// Asks the sync server where to sign in, and that place for its endpoints.
    async fn describe(&mut self) -> Result<ServerInfo, Error> {
        if let Some(info) = &self.info {
            return Ok(info.clone());
        }
        let server = self.server.clone().ok_or(Error::BadAddress)?;
        let not_a_server = || Error::Server("That address is not a Vyuha sync server.".into());
        let about = object(&self.http, under(&server, ".well-known/vyuha-sync"), "The sync server").await?;
        let issuer = about["issuer"].as_str().and_then(address).ok_or_else(not_a_server)?;
        let client_id = about["client_id"].as_str().ok_or_else(not_a_server)?.to_string();
        let redirect_uris: Vec<Url> = about["redirect_uris"].as_array().ok_or_else(not_a_server)?.iter().filter_map(|u| Url::parse(u.as_str()?).ok()).collect();
        if redirect_uris.is_empty() || !redirect_uris.iter().all(|u| u.scheme() == "http" && u.host_str() == Some("127.0.0.1") && u.port().is_some()) {
            return Err(not_a_server());
        }
        let openid = object(&self.http, under(&issuer, ".well-known/openid-configuration"), "The sign-in server").await?;
        let (Some(authorization), Some(token)) = (openid["authorization_endpoint"].as_str().and_then(address), openid["token_endpoint"].as_str().and_then(endpoint)) else {
            return Err(Error::Server("The sign-in server did not describe itself.".into()));
        };
        let info = ServerInfo { client_id, scope: about["scope"].as_str().unwrap_or("openid").to_string(), redirect_uris, authorization, token };
        self.info = Some(info.clone());
        Ok(info)
    }

    /// Signs in through the browser, which `open` is asked to show.
    pub async fn sign_in(&mut self, open: impl FnOnce(&str)) -> Result<(), Error> {
        let server = self.server.clone().ok_or(Error::BadAddress)?;
        let info = self.describe().await?;
        let (listener, redirect) = listening(&info.redirect_uris).await?;

        let (verifier, state) = (random(), random());
        let challenge = base64url(&sha2::Sha256::digest(verifier.as_bytes()));
        let mut url = info.authorization.clone();
        url.query_pairs_mut()
            .append_pair("response_type", "code")
            .append_pair("client_id", &info.client_id)
            .append_pair("redirect_uri", redirect.as_str())
            .append_pair("scope", &info.scope)
            .append_pair("state", &state)
            .append_pair("code_challenge", &challenge)
            .append_pair("code_challenge_method", "S256");
        open(url.as_str());

        let answer = tokio::time::timeout(Duration::from_secs(300), callback(&listener, redirect.path()))
            .await
            .map_err(|_| Error::SignIn("nothing came back from the browser in time".into()))??;
        if answer.get("state") != Some(&state) {
            return Err(Error::SignIn("the reply did not match the request".into()));
        }
        if let Some(error) = answer.get("error") {
            return Err(Error::SignIn(answer.get("error_description").unwrap_or(error).clone()));
        }
        let code = answer.get("code").ok_or_else(|| Error::SignIn("no code came back".into()))?;
        let granted = self
            .grant(&info, &[("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect.as_str()), ("client_id", &info.client_id), ("code_verifier", &verifier)])
            .await?;
        save_tokens(&server, &granted);
        self.tokens = Some(granted);
        Ok(())
    }

    /// A token good for at least the next half minute, refreshed if need be.
    /// `fresh` forces a refresh, for after the server has refused one.
    pub async fn access_token(&mut self, fresh: bool) -> Result<String, Error> {
        let (Some(server), Some(tokens)) = (self.server.clone(), self.tokens.clone()) else { return Err(Error::SignedOut) };
        if !fresh && tokens.expires - apple_seconds() > 30.0 {
            return Ok(tokens.access);
        }
        let Some(refresh) = tokens.refresh.clone() else {
            self.sign_out();
            return Err(Error::SignedOut);
        };
        let info = self.describe().await?;
        match self.grant(&info, &[("grant_type", "refresh_token"), ("refresh_token", &refresh), ("client_id", &info.client_id)]).await {
            Ok(mut renewed) => {
                renewed.name = renewed.name.or(tokens.name);
                renewed.refresh = renewed.refresh.or(Some(refresh));
                save_tokens(&server, &renewed);
                self.tokens = Some(renewed.clone());
                Ok(renewed.access)
            }
            // The session has ended: only signing in again will do.
            Err(Error::SignIn(_)) => {
                self.sign_out();
                Err(Error::SignedOut)
            }
            Err(other) => Err(other),
        }
    }

    async fn grant(&self, info: &ServerInfo, form: &[(&str, &str)]) -> Result<Tokens, Error> {
        let response = self.http.post(info.token.clone()).form(form).send().await.map_err(|e| Error::Server(format!("The sign-in server could not be reached: {}", plain(&e))))?;
        let status = response.status().as_u16();
        let body: Value = response.json().await.unwrap_or(Value::Null);
        let Some(access) = body["access_token"].as_str().filter(|_| status == 200) else {
            let detail = body["error_description"].as_str().or(body["error"].as_str()).map(str::to_string).unwrap_or_else(|| format!("status {status}"));
            // 4xx is the server's answer; anything else is trouble reaching it.
            return Err(if (400..500).contains(&status) { Error::SignIn(detail) } else { Error::Server(format!("The sign-in server failed: {detail}")) });
        };
        Ok(Tokens {
            access: access.to_string(),
            refresh: body["refresh_token"].as_str().map(str::to_string),
            expires: apple_seconds() + body["expires_in"].as_f64().unwrap_or(60.0),
            name: body["id_token"].as_str().and_then(name_in),
        })
    }
}

/// Listens on the first of the allowed addresses whose port is free.
async fn listening(candidates: &[Url]) -> Result<(tokio::net::TcpListener, Url), Error> {
    for candidate in candidates {
        let Some(port) = candidate.port() else { continue };
        if let Ok(listener) = tokio::net::TcpListener::bind(("127.0.0.1", port)).await {
            return Ok((listener, candidate.clone()));
        }
    }
    Err(Error::SignIn("no port on this computer was free to receive the reply".into()))
}

/// Waits on the port for the browser to come back from signing in, and gives
/// the query of the request it makes to the redirect path. Anything else is
/// answered 404 and waited past.
async fn callback(listener: &tokio::net::TcpListener, path: &str) -> Result<HashMap<String, String>, Error> {
    loop {
        let (mut stream, _) = listener.accept().await.map_err(|_| Error::SignIn("the reply could not be received".into()))?;
        let mut buffer = vec![0u8; 16 * 1024];
        let read = match tokio::time::timeout(Duration::from_secs(5), stream.read(&mut buffer)).await {
            Ok(Ok(read)) => read,
            _ => continue,
        };
        // "GET /callback?code=…&state=… HTTP/1.1"
        let head = String::from_utf8_lossy(&buffer[..read]);
        let mut parts = head.lines().next().unwrap_or("").split(' ');
        let target = match (parts.next(), parts.next()) {
            (Some("GET"), Some(target)) => Url::parse(&format!("http://127.0.0.1{target}")).ok(),
            _ => None,
        };
        let Some(target) = target.filter(|t| t.path() == path) else {
            reply(&mut stream, "404 Not Found", "Not found.").await;
            continue;
        };
        let query: HashMap<String, String> = target.query_pairs().into_owned().collect();
        let failed = query.contains_key("error") || !query.contains_key("code");
        reply(&mut stream, "200 OK", if failed { "Vyuha could not sign you in. You can close this window." } else { "Signed in to Vyuha. You can close this window." }).await;
        return Ok(query);
    }
}

async fn reply(stream: &mut tokio::net::TcpStream, status: &str, text: &str) {
    let body = format!("<!doctype html><meta charset=\"utf-8\"><title>Vyuha</title><body style=\"font: 16px system-ui, sans-serif; margin: 3em\">{text}</body>");
    let head = format!("HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n", body.len());
    let _ = stream.write_all(format!("{head}{body}").as_bytes()).await;
    let _ = stream.shutdown().await;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_https_or_this_computer_is_a_server_address() {
        assert_eq!(address(" https://sync.example.com/ ").unwrap().as_str(), "https://sync.example.com/");
        assert!(address("http://localhost:8099").is_some() && address("http://127.0.0.1:8099/").is_some());
        assert!(address("http://sync.example.com").is_none() && address("sync.example.com").is_none());
        assert!(address("https://sync.example.com/?x=1").is_none() && address("https://sync.example.com/#x").is_none());
        assert!(endpoint("https://sso.example.com/token?realm=a").is_some());
    }

    #[test]
    fn paths_join_under_a_base_with_or_without_a_slash() {
        let base = address("https://sso.example.com/realms/home").unwrap();
        assert_eq!(under(&base, ".well-known/openid-configuration").as_str(), "https://sso.example.com/realms/home/.well-known/openid-configuration");
        assert_eq!(under(&address("https://sync.example.com").unwrap(), "v1/profile").as_str(), "https://sync.example.com/v1/profile");
    }

    #[test]
    fn the_name_is_read_from_an_id_token() {
        let token = format!("x.{}.y", base64url(br#"{"preferred_username":"sam","email":"s@example.com"}"#));
        assert_eq!(name_in(&token).as_deref(), Some("sam"));
        assert_eq!(name_in("nonsense"), None);
    }

    #[tokio::test]
    async fn the_browser_s_return_is_received_once_on_the_redirect_path() {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let ask = move |path: &'static str| async move {
            let mut stream = tokio::net::TcpStream::connect(("127.0.0.1", port)).await.unwrap();
            stream.write_all(format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n").as_bytes()).await.unwrap();
            let mut text = String::new();
            stream.read_to_string(&mut text).await.unwrap();
            text
        };
        let browser = tokio::spawn(async move { (ask("/favicon.ico").await, ask("/callback?code=abc&state=s%20t").await) });
        let query = callback(&listener, "/callback").await.unwrap();
        assert_eq!(query["code"], "abc");
        assert_eq!(query["state"], "s t");
        let (other, answer) = browser.await.unwrap();
        assert!(other.starts_with("HTTP/1.1 404") && answer.contains("Signed in to Vyuha"));
    }
}
