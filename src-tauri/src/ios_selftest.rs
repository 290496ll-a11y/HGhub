//! iOS 模拟器冒烟自检：只在调试构建且带 `--hghub-ios-selftest` 启动参数时运行。
//! 依次驱动方向锁定、网页登录（先保持再取消，重新打开并自动完成），结果写入
//! Documents/hghub-ios-selftest.json，并向 stderr 打印阶段标记供 CI 安排截图。
use hghub_hpp::web_login::{LoginConditions, LoginRequest, WebLoginProvider};
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tauri::Manager;
use tokio_util::sync::CancellationToken;

const LOGIN_URL: &str = "https://github.com/";

fn mark(stage: &str) {
    eprintln!("HGHUB_SELFTEST {stage}");
}

pub fn maybe_start(app: &tauri::AppHandle) {
    if !std::env::args().any(|arg| arg == "--hghub-ios-selftest") {
        return;
    }
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let report = run(&app).await;
        match app.path().document_dir().map(|dir| dir.join("hghub-ios-selftest.json")) {
            Ok(path) => {
                if let Err(error) = std::fs::write(path, report.to_string()) {
                    mark(&format!("report-error {error}"));
                }
            }
            Err(error) => mark(&format!("report-error {error}")),
        }
        mark("done");
    });
}

async fn orientation(app: &tauri::AppHandle, landscape: bool) -> Value {
    app.state::<crate::commands::OrientationPlugin>()
        .0
        .run_mobile_plugin_async::<()>("setOrientation", json!({"landscape": landscape}))
        .await
        .map_or_else(|error| json!(error.to_string()), |()| json!("ok"))
}

fn request(required: &[&str]) -> LoginRequest {
    LoginRequest {
        url: LOGIN_URL.into(),
        title: Some("冒烟自检".into()),
        done_when: LoginConditions {
            url_prefix: Some(LOGIN_URL.into()),
            cookie_names: required.iter().map(|name| name.to_string()).collect(),
        },
        timeout_sec: 60,
    }
}

async fn run(app: &tauri::AppHandle) -> Value {
    tokio::time::sleep(Duration::from_secs(4)).await;
    let lock = orientation(app, true).await;
    mark("locked");
    tokio::time::sleep(Duration::from_secs(8)).await;
    let release = orientation(app, false).await;
    mark("released");
    tokio::time::sleep(Duration::from_secs(2)).await;

    let provider = app.state::<crate::mobile_login::MobileLogin>().inner().clone();
    let supported = provider
        .supported()
        .await
        .map_or_else(|error| json!(error.to_string()), |ok| json!(ok));

    // 要求一个不会出现的 Cookie，窗口停留到取消，供 CI 截图。
    mark("login-open");
    let cancel = CancellationToken::new();
    let trigger = cancel.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(12)).await;
        trigger.cancel();
    });
    let held = provider.open(
        "selftest".into(),
        Arc::new(request(&["hghub-selftest-absent"])),
        cancel,
    );
    let held = match held.await {
        Err(error) if error.code == "CANCELLED" => json!("cancelled"),
        Ok(_) => json!("unexpected completion"),
        Err(error) => json!({"error": error.to_string()}),
    };
    mark("login-closed");
    tokio::time::sleep(Duration::from_secs(2)).await;

    let started = Instant::now();
    let reopened = tokio::time::timeout(
        Duration::from_secs(45),
        provider.open(
            "selftest".into(),
            Arc::new(request(&["_gh_sess"])),
            CancellationToken::new(),
        ),
    )
    .await;
    let completed = match reopened {
        Ok(Ok(done)) => json!({
            "finalUrl": done.final_url,
            "cookies": done.cookies.iter().map(|c| c["name"].as_str().unwrap_or_default()).collect::<Vec<_>>(),
            "ms": started.elapsed().as_millis() as u64,
        }),
        Ok(Err(error)) => json!({"error": error.to_string()}),
        Err(_) => json!("timeout"),
    };
    json!({
        "orientation": {"lock": lock, "release": release},
        "login": {"supported": supported, "held": held, "completed": completed},
    })
}
