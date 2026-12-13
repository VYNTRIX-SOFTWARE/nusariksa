#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::{fs, path::PathBuf, sync::atomic::{AtomicBool, Ordering}, time::Duration};
use tauri::{
    webview::{DownloadEvent, NewWindowResponse},
    AppHandle, Manager, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent,
};

const LOCAL: &str = "http://localhost:3000";
const CONNECTION: &str = "connection";
const WORKSPACE: &str = "workspace";
static CONNECTING: AtomicBool = AtomicBool::new(false);

struct ConnectGuard;
impl Drop for ConnectGuard {
    fn drop(&mut self) { CONNECTING.store(false, Ordering::Release); }
}
fn connection_origin(url: &Url) -> bool {
    url.scheme() == "http" && url.host_str() == Some("tauri.localhost")
        && url.port().is_none() && url.username().is_empty() && url.password().is_none()
}


fn canonical_origin(raw: &str, local: &str) -> Result<Url, String> {
    let raw = raw.trim();
    if raw.len() > 512 || raw.contains('\\') || raw.chars().any(char::is_control) {
        return Err("Alamat server tidak valid.".into());
    }
    let url = Url::parse(raw).map_err(|_| "Alamat server tidak valid.".to_owned())?;
    if !url.username().is_empty() || url.password().is_some()
        || url.path() != "/" || url.query().is_some() || url.fragment().is_some()
        || url.host_str().is_none()
        || raw.split("://").nth(1).is_some_and(|s| s.split('/').next().unwrap_or("").contains('@'))
    {
        return Err("Masukkan origin server saja, tanpa path atau kredensial.".into());
    }
    let host = url.host_str().unwrap_or("").trim_end_matches('.').to_ascii_lowercase();
    if url.scheme() == "http" && url.as_str() == format!("{local}/") {
        return Ok(url);
    }
    if url.scheme() != "https" || host == "localhost" || host.ends_with(".localhost") {
        return Err("Gunakan HTTPS untuk server jaringan; HTTP hanya untuk aplikasi lokal.".into());
    }
    Ok(url)
}

fn installed_client() -> Result<bool, String> {
    let exe = std::env::current_exe().map_err(|_| "Lokasi aplikasi tidak diketahui.".to_owned())?;
    let marker = exe.parent().ok_or("Lokasi aplikasi tidak diketahui.")?.join("installation-mode.txt");
    match fs::read_to_string(marker) {
        Ok(mode) => match mode.as_str() {
            "client" => Ok(true),
            "standalone" | "server" => Ok(false),
            _ => Err("Jenis instalasi tidak valid.".into()),
        },
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(_) => Err("Jenis instalasi tidak dapat dibaca.".into()),
    }
}

fn local_origin_from_port(raw: &str) -> Result<String, String> {
    let port: u16 = raw.parse().map_err(|_| "Port lokal tidak valid.".to_owned())?;
    if !(3000..=3099).contains(&port) || raw != port.to_string() {
        return Err("Port lokal tidak valid.".into());
    }
    Ok(format!("http://localhost:{port}"))
}

fn installed_local_origin() -> Result<String, String> {
    let exe = std::env::current_exe().map_err(|_| "Lokasi aplikasi tidak diketahui.".to_owned())?;
    let dir = exe.parent().ok_or("Lokasi aplikasi tidak diketahui.")?;
    let marker = dir.join("local-port.txt");
    match fs::symlink_metadata(&marker) {
        Ok(meta) if meta.is_file() && !meta.file_type().is_symlink() && meta.len() == 4 => {
            let value = fs::read_to_string(marker).map_err(|_| "Port lokal tidak dapat dibaca.".to_owned())?;
            local_origin_from_port(&value)
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound && !dir.join("installation-mode.txt").exists() => Ok(LOCAL.into()),
        _ => Err("Konfigurasi port instalasi tidak tersedia.".into()),
    }
}

fn origin_for_mode(raw: &str, client: bool, local: &str) -> Result<Url, String> {
    let origin = canonical_origin(raw, local)?;
    if client && origin.scheme() != "https" {
        return Err("Client memerlukan alamat HTTPS server lembaga.".into());
    }
    Ok(origin)
}

#[tauri::command]
fn client_installation(window: WebviewWindow) -> Result<bool, String> {
    require_connection(&window)?;
    installed_client()
}

fn allowed_navigation(target: &Url, origin: &Url) -> bool {
    target.origin() == origin.origin()
        && target.scheme() == origin.scheme()
        && target.username().is_empty()
        && target.password().is_none()
}

// Existing exports may use same-origin blob URLs; arbitrary external downloads are denied.
fn allowed_download(target: &Url, origin: &Url) -> bool {
    if target.scheme() == "blob" {
        return Url::parse(target.path())
            .map(|inner| allowed_navigation(&inner, origin))
            .unwrap_or(false);
    }
    allowed_navigation(target, origin)
}

fn require_connection(window: &WebviewWindow) -> Result<(), String> {
    if window.label() != CONNECTION {
        return Err("Akses tidak diizinkan.".into());
    }
    let url = window.url().map_err(|_| "Akses tidak diizinkan.".to_owned())?;
    if !connection_origin(&url) {
        return Err("Akses tidak diizinkan.".into());
    }
    Ok(())
}

fn config_path(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_config_dir()
        .map(|dir| dir.join("server-origin.txt"))
        .map_err(|_| "Direktori konfigurasi tidak tersedia.".into())
}

#[tauri::command]
fn saved_origin(window: WebviewWindow, app: AppHandle, local_only: Option<bool>) -> Result<String, String> {
    require_connection(&window)?;
    let client = installed_client()?;
    let local = if client { String::new() } else { installed_local_origin()? };
    if local_only.unwrap_or(false) { return Ok(local); }
    let path = config_path(&app)?;
    match fs::metadata(&path) {
        Ok(meta) if meta.len() <= 512 => {
            let raw = fs::read_to_string(path).map_err(|_| "Konfigurasi tidak dapat dibaca.".to_owned())?;
            // A saved local port can become stale after a fresh install.
            if !client && raw.starts_with("http://localhost:") { return Ok(local); }
            origin_for_mode(&raw, client, &local).map(|url| url.origin().ascii_serialization())
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(local),
        _ => Err("Konfigurasi koneksi tidak valid.".into()),
    }
}

async fn probe(origin: &Url) -> Result<(), String> {
    let client = reqwest::Client::builder()
        .use_native_tls()
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .timeout(Duration::from_secs(8))
        .build()
        .map_err(|_| "Pemeriksaan koneksi tidak tersedia.".to_owned())?;
    let url = origin.join("ready").map_err(|_| "Alamat server tidak valid.".to_owned())?;
    let mut response = client.get(url).send().await
        .map_err(|_| "Server tidak terjangkau atau sertifikat HTTPS tidak dipercaya.".to_owned())?;
    if response.status() != reqwest::StatusCode::OK {
        return Err("Server belum siap. Periksa alamat dan layanan NusaRiksa.".into());
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| "Respons server tidak valid.".to_owned())? {
        if body.len() + chunk.len() > 128 {
            return Err("Respons readiness tidak dikenali.".into());
        }
        body.extend_from_slice(&chunk);
    }
    if body != br#"{"status":"ready"}"# {
        return Err("Respons readiness tidak dikenali.".into());
    }
    Ok(())
}

#[tauri::command]
async fn connect_server(window: WebviewWindow, app: AppHandle, address: String) -> Result<(), String> {
    require_connection(&window)?;
    let client = installed_client()?;
    let local = if client { String::new() } else { installed_local_origin()? };
    let origin = origin_for_mode(&address, client, &local)?;
    if CONNECTING.swap(true, Ordering::AcqRel) {
        return Err("Pemeriksaan koneksi sedang berlangsung.".into());
    }
    let _guard = ConnectGuard;
    if app.get_webview_window(WORKSPACE).is_some() {
        return Err("Jendela aplikasi sudah terbuka.".into());
    }
    probe(&origin).await?;
    // Save only the validated origin, never passwords, cookies or database configuration.
    let path = config_path(&app)?;
    fs::create_dir_all(path.parent().ok_or("Direktori konfigurasi tidak tersedia.")?)
        .map_err(|_| "Konfigurasi tidak dapat disimpan.".to_owned())?;
    fs::write(&path, origin.origin().ascii_serialization())
        .map_err(|_| "Konfigurasi tidak dapat disimpan.".to_owned())?;

    let nav_origin = origin.clone();
    let download_origin = origin.clone();
    let workspace = WebviewWindowBuilder::new(&app, WORKSPACE, WebviewUrl::External(origin))
        .title("NusaRiksa")
        .inner_size(1280.0, 800.0)
        .min_inner_size(850.0, 600.0)
        .devtools(false)
        .incognito(true)
        .disable_drag_drop_handler()
        .on_navigation(move |url| allowed_navigation(url, &nav_origin))
        .on_new_window(|_, _| NewWindowResponse::Deny)
        .on_download(move |_, event| match event {
            DownloadEvent::Requested { url, .. } => allowed_download(&url, &download_origin),
            DownloadEvent::Finished { .. } => true,
            _ => false,
        })
        .build()
        .map_err(|_| "Jendela aplikasi tidak dapat dibuka.".to_owned())?;
    let owner = app.clone();
    workspace.on_window_event(move |event| {
        if matches!(event, WindowEvent::Destroyed) {
            if let Some(connection) = owner.get_webview_window(CONNECTION) {
                let _ = connection.show();
                let _ = connection.set_focus();
            }
        }
    });
    window.hide().map_err(|_| "Jendela koneksi tidak dapat disembunyikan.".to_owned())?;
    Ok(())
}

fn main() {
    tauri::Builder::default()
        .setup(|app| {
            WebviewWindowBuilder::new(app, CONNECTION, WebviewUrl::App("index.html".into()))
                .title("NusaRiksa — Koneksi")
                .inner_size(620.0, 500.0)
                .min_inner_size(480.0, 420.0)
                .devtools(false)
                .disable_drag_drop_handler()
                .on_navigation(connection_origin)
                .on_new_window(|_, _| NewWindowResponse::Deny)
                .on_download(|_, _| false)
                .build()?;
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![saved_origin, connect_server, client_installation])
        .run(tauri::generate_context!())
        .expect("NusaRiksa Desktop could not start");
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn origin_policy() {
        assert!(canonical_origin(LOCAL, LOCAL).is_ok());
        assert!(canonical_origin("https://nusariksa.example.test:8443", LOCAL).is_ok());
        for raw in [
            "http://192.168.1.1:3000", "http://127.0.0.1:3000",
            "http://localhost:3001", "https://tauri.localhost",
            "https://tauri.localhost.", "https://user:pass@example.test",
            "https://@example.test", "https://example.test/a",
            "https://example.test/?token=1", "https://example.test/#x",
            "file:///C:/Windows", "javascript:alert(1)", "https://example.test\\@evil.test",
        ] {
            assert!(canonical_origin(raw, LOCAL).is_err(), "{raw}");
        }
    }
    #[test]
    fn client_requires_https() {
        assert!(origin_for_mode(LOCAL, true, LOCAL).is_err());
        assert!(origin_for_mode(LOCAL, false, LOCAL).is_ok());
        let alternate = local_origin_from_port("3001").unwrap();
        assert!(origin_for_mode(&alternate, false, &alternate).is_ok());
        assert!(origin_for_mode(LOCAL, false, &alternate).is_err());
        assert!(origin_for_mode(&alternate, true, &alternate).is_err());
        for invalid in ["2999", "3100", "03001", "3001\n"] { assert!(local_origin_from_port(invalid).is_err()); }
        assert!(origin_for_mode("https://bank.example.test:8443", true, LOCAL).is_ok());
        assert!(origin_for_mode("http://192.168.1.2:3000", true, LOCAL).is_err());
    }
    #[test]
    fn navigation_and_download_policy() {
        let origin = canonical_origin("https://bank.example.test:8443", LOCAL).unwrap();
        for url in ["https://bank.example.test:8443/", "https://bank.example.test:8443/report.pdf"] {
            assert!(allowed_navigation(&Url::parse(url).unwrap(), &origin));
        }
        for url in ["http://bank.example.test:8443/", "https://bank.example.test/", "https://evil.test/", "http://tauri.localhost/", "file:///C:/secret", "https://user@bank.example.test:8443/"] {
            assert!(!allowed_navigation(&Url::parse(url).unwrap(), &origin));
        }
        assert!(allowed_download(&Url::parse("blob:https://bank.example.test:8443/id").unwrap(), &origin));
        assert!(!allowed_download(&Url::parse("blob:https://evil.test/id").unwrap(), &origin));
    }
}
