fn main() {
    tauri_build::build();
    // tauri-build links its Common Controls v6 manifest only into binary targets.
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows")
        && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
    {
        let out = std::env::var("OUT_DIR").unwrap();
        println!("cargo:rustc-link-arg-examples={out}/resource.lib");
    }
    // The Swift plugins in src-tauri/ios are compiled into the Rust library here, the
    // same way official Tauri plugins do it, so Xcode links them as part of the app.
    #[cfg(target_os = "macos")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("ios") {
        println!("cargo:rerun-if-env-changed=DEP_TAURI_IOS_LIBRARY_PATH");
        // The package manifest imports Tauri's Swift module from the path the tauri
        // crate exports to its dependents.
        std::env::set_var(
            "HGHUB_TAURI_SWIFT_API",
            std::env::var("DEP_TAURI_IOS_LIBRARY_PATH")
                .expect("missing `DEP_TAURI_IOS_LIBRARY_PATH`. Make sure `tauri` is a dependency."),
        );
        let manifest_dir = std::env::var("CARGO_MANIFEST_DIR").unwrap();
        tauri_utils::build::link_apple_library(
            "hghub-ios",
            std::path::Path::new(&manifest_dir).join("ios"),
        );
    }
}
