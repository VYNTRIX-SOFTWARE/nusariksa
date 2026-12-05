fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new().app_manifest(
            tauri_build::AppManifest::new().commands(&["saved_origin", "connect_server", "client_installation"]),
        ),
    )
    .expect("failed to build desktop configuration");
}
