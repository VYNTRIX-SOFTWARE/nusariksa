#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use std::{fs, path::PathBuf, process::{Command, Stdio}, sync::atomic::{AtomicBool, Ordering}};
use tauri::{webview::NewWindowResponse, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
static BUSY: AtomicBool = AtomicBool::new(false);
struct Guard;
impl Drop for Guard { fn drop(&mut self) { BUSY.store(false, Ordering::Release); } }

fn local_origin(url: &Url) -> bool {
    url.scheme() == "http" && url.host_str() == Some("tauri.localhost")
        && url.port().is_none() && url.username().is_empty() && url.password().is_none()
}
fn authorize(window: &WebviewWindow) -> Result<(), String> {
    if window.label() != "manager" || !window.url().map(|u| local_origin(&u)).unwrap_or(false) {
        return Err("Akses tidak diizinkan.".into());
    }
    Ok(())
}
fn action_allowed(action: &str) -> bool {
    matches!(action, "start" | "stop" | "restart" | "network" | "local" | "recover" | "backup" | "verify" | "diagnostics" | "rehearse" | "audit" | "restore" | "restore-recover" | "restore-portable")
}
fn install_root() -> Result<PathBuf, String> {
    let exe = std::env::current_exe().map_err(|_| "Lokasi Manager tidak tersedia.")?;
    let root = exe.parent().ok_or("Lokasi Manager tidak tersedia.")?.to_path_buf();
    let marker = fs::read_to_string(root.join("installation-mode.txt")).map_err(|_| "Instalasi tidak ditemukan.")?;
    if !matches!(marker.as_str(), "standalone" | "server") {
        return Err("Manager hanya tersedia pada Standalone dan Server.".into());
    }
    Ok(root)
}
#[cfg(windows)]
fn powershell() -> Result<PathBuf, String> {
    let root = std::env::var_os("SystemRoot").ok_or("Windows tidak tersedia.")?;
    Ok(PathBuf::from(root).join(r"System32\WindowsPowerShell\v1.0\powershell.exe"))
}
#[cfg(windows)]
fn hidden_command(path: PathBuf) -> Command {
    use std::os::windows::process::CommandExt;
    let mut c = Command::new(path);
    c.creation_flags(0x08000000);
    c
}
#[tauri::command]
async fn manager_status(window: WebviewWindow) -> Result<String, String> {
    authorize(&window)?;
    #[cfg(windows)]
    {
        let root = install_root()?;
        tauri::async_runtime::spawn_blocking(move || {
            let result = hidden_command(powershell()?)
                .args(["-NoLogo","-NoProfile","-NonInteractive","-File"])
                .arg(root.join("tools").join("manager.ps1")).args(["-Action","status"])
                .stdin(Stdio::null()).stderr(Stdio::null()).output()
                .map_err(|_| "Status layanan tidak tersedia.".to_owned())?;
            if !result.status.success() || result.stdout.len() > 4096 {
                return Err("Status layanan tidak tersedia.".into());
            }
            String::from_utf8(result.stdout).map_err(|_| "Respons status tidak valid.".into())
        }).await.map_err(|_| "Pemeriksaan status gagal.".to_owned())?
    }
    #[cfg(not(windows))]
    { Err("Manager memerlukan Windows.".into()) }
}
#[tauri::command]
async fn manager_action(window: WebviewWindow, action: String) -> Result<(), String> {
    authorize(&window)?;
    if !action_allowed(&action) { return Err("Operasi tidak diizinkan.".into()); }
    if BUSY.swap(true, Ordering::AcqRel) { return Err("Operasi sedang berjalan.".into()); }
    let _guard = Guard;
    #[cfg(windows)]
    {
        let root = install_root()?;
        // The launcher only accepts a fixed enum. All operator input is collected
        // in the elevated local console, never passed through webview IPC.
        tauri::async_runtime::spawn_blocking(move || {
            let result = hidden_command(powershell()?)
                .args(["-NoProfile","-NonInteractive","-File"])
                .arg(root.join("tools").join("manager-launch.ps1"))
                .args(["-Action", &action])
                .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())
                .status().map_err(|_| "Operasi tidak dapat dijalankan.".to_owned())?;
            if result.success() { Ok(()) } else { Err("Operasi dibatalkan atau gagal. Periksa konsol administrator.".into()) }
        }).await.map_err(|_| "Operasi gagal.".to_owned())?
    }
    #[cfg(not(windows))]
    { Err("Manager memerlukan Windows.".into()) }
}
fn main() {
    tauri::Builder::default()
        .setup(|app| {
            WebviewWindowBuilder::new(app, "manager", WebviewUrl::App("manager.html".into()))
                .title("NusaRiksa Manager").inner_size(1050.0, 760.0).min_inner_size(650.0, 550.0)
                .devtools(false).disable_drag_drop_handler()
                .on_navigation(local_origin).on_new_window(|_, _| NewWindowResponse::Deny)
                .on_download(|_, _| false).build()?;
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![manager_status, manager_action])
        .run(tauri::generate_context!()).expect("NusaRiksa Manager could not start");
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn action_allowlist() {
        for a in ["start","stop","restart","network","local","recover","backup","verify","diagnostics","rehearse","audit","restore","restore-recover","restore-portable"] { assert!(action_allowed(a)); }
        for a in ["status","restore-other","powershell","restart; whoami","../backup","", "Start"] { assert!(!action_allowed(a)); }
    }
    #[test]
    fn manager_local_origin() {
        assert!(local_origin(&Url::parse("http://tauri.localhost/manager.html").unwrap()));
        for a in ["https://tauri.localhost/","http://localhost:3000/","https://bank.test/","file:///C:/Windows"] {
            assert!(!local_origin(&Url::parse(a).unwrap()));
        }
    }
}
