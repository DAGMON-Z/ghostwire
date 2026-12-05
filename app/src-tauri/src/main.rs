// Ghostwire desktop app (Linux + Windows).
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod core;
mod profile;

use crate::core::{Core, Status};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;
use tauri::Manager;

#[derive(Serialize, Deserialize, Default, Clone)]
struct Settings {
    key: Option<String>, // gw1:... (stored only on this computer, owner-only file)
    #[serde(default)]
    device: Option<String>, // random id for automatic access (kept so a reinstall gets the same login)
    #[serde(default = "auto")]
    mode: String,
}

fn auto() -> String {
    "auto".into()
}

struct AppState {
    core: Mutex<Core>,
    settings: Mutex<Settings>,
    settings_path: PathBuf,
    engine_dir: PathBuf,
}

#[derive(Serialize)]
struct Info {
    has_key: bool,
    server: Option<String>,
    mode: String,
    version: String,
    auto: bool, // this build can get access by itself
}

impl AppState {
    fn save(&self) -> Result<(), String> {
        let s = self.settings.lock().unwrap().clone();
        core::save_private(&self.settings_path, &serde_json::to_string_pretty(&s).unwrap_or_default())
    }
    fn access(&self) -> Option<profile::Access> {
        self.settings.lock().unwrap().key.as_deref().and_then(|k| profile::parse(k).ok())
    }
}

#[tauri::command]
fn get_info(state: tauri::State<AppState>) -> Info {
    let mode = state.settings.lock().unwrap().mode.clone();
    let access = state.access();
    Info {
        has_key: access.is_some(),
        server: access.map(|a| a.ip),
        mode,
        version: env!("CARGO_PKG_VERSION").into(),
        auto: profile::access_url().is_some(),
    }
}

/// First launch: get this device's own access silently. No sign-up, no sign-in.
#[tauri::command(async)]
fn auto_setup(state: tauri::State<AppState>) -> Result<String, String> {
    let url = profile::access_url().ok_or("This version can't get access by itself. Paste a key instead.")?;
    let device = {
        let mut s = state.settings.lock().unwrap();
        s.device.get_or_insert_with(profile::new_device_id).clone()
    };
    state.save()?;
    let access = profile::fetch_access(&url, &device)?;
    state.settings.lock().unwrap().key = Some(profile::encode(&access));
    state.save()?;
    Ok(access.ip)
}

#[tauri::command(async)]
fn import_key(text: String, state: tauri::State<AppState>) -> Result<String, String> {
    let access = profile::parse(&text)?;
    state.core.lock().unwrap().stop();
    state.settings.lock().unwrap().key = Some(profile::encode(&access));
    state.save()?;
    Ok(access.ip)
}

#[tauri::command]
fn get_key(state: tauri::State<AppState>) -> Result<String, String> {
    state.settings.lock().unwrap().key.clone().ok_or("No key yet".into())
}

#[tauri::command(async)]
fn forget_key(state: tauri::State<AppState>) -> Result<(), String> {
    state.core.lock().unwrap().stop();
    state.settings.lock().unwrap().key = None;
    state.save()
}

#[tauri::command(async)]
fn connect(state: tauri::State<AppState>) -> Result<(), String> {
    let access = state.access().ok_or("Add your access key first.")?;
    let mode = state.settings.lock().unwrap().mode.clone();
    let (port, secret) = Core::prepare();
    let config = profile::build_config(&access, &mode, port, &secret);
    state.core.lock().unwrap().start(&config, port, &secret, &state.engine_dir)
}

#[tauri::command(async)]
fn disconnect(state: tauri::State<AppState>) -> Result<(), String> {
    state.core.lock().unwrap().stop();
    Ok(())
}

#[tauri::command(async)]
fn set_mode(mode: String, state: tauri::State<AppState>) -> Result<(), String> {
    if !["auto", "hysteria2", "reality"].contains(&mode.as_str()) {
        return Err("Unknown mode".into());
    }
    state.settings.lock().unwrap().mode = mode.clone();
    state.save()?;
    let mut core = state.core.lock().unwrap();
    if core.is_running() {
        core.set_mode(&mode)?; // switches live, no reconnect
    }
    Ok(())
}

#[tauri::command]
fn status(state: tauri::State<AppState>) -> Status {
    let mode = state.settings.lock().unwrap().mode.clone();
    state.core.lock().unwrap().status(&mode)
}

/// No window: `ghostwire --headless KEY_OR_PROFILE_FILE [--mode auto] [--seconds 30]`
/// Connects, prints status every 2 s, then disconnects. For tests and servers.
fn headless(args: &[String]) -> i32 {
    let arg = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned();
    let Some(src) = args.iter().skip(2).find(|a| !a.starts_with("--") && Some(*a) != arg("--mode").as_ref() && Some(*a) != arg("--seconds").as_ref() && Some(*a) != arg("--device").as_ref()).cloned() else {
        eprintln!("usage: ghostwire --headless KEY_OR_FILE [--mode auto|hysteria2|reality] [--seconds N] [--print-config]");
        return 2;
    };
    let text = std::fs::read_to_string(&src).unwrap_or(src);
    let parsed = if text.starts_with("http://") || text.starts_with("https://") {
        let device = arg("--device").unwrap_or_else(profile::new_device_id);
        println!("getting access automatically (device {device})");
        profile::fetch_access(&text, &device)
    } else {
        profile::parse(&text)
    };
    let access = match parsed {
        Ok(a) => a,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };
    let mode = arg("--mode").unwrap_or_else(auto);
    let (port, secret) = Core::prepare();
    let config = profile::build_config(&access, &mode, port, &secret);
    if args.iter().any(|a| a == "--print-config") {
        println!("{}", serde_json::to_string_pretty(&config).unwrap());
        return 0;
    }
    let seconds: u64 = arg("--seconds").and_then(|s| s.parse().ok()).unwrap_or(30);
    let dir = std::env::temp_dir().join(format!("ghostwire-headless-{}", std::process::id()));
    let mut core = Core::new();
    if let Err(e) = core.start(&config, port, &secret, &dir) {
        eprintln!("connect failed: {e}");
        return 1;
    }
    println!("connected (key {}) mode={mode}", profile::encode(&access).len());
    for _ in 0..seconds.div_ceil(2) {
        std::thread::sleep(std::time::Duration::from_secs(2));
        let s = core.status(&mode);
        println!("state={} route={} ping={:?} down={}B/s total_down={}B error={:?}",
                 s.state, s.route.unwrap_or_default(), s.ping, s.down, s.total_down, s.error);
        if s.state == "error" || s.state == "off" {
            return 1;
        }
    }
    core.stop();
    let _ = std::fs::remove_dir_all(&dir);
    println!("disconnected");
    0
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) == Some("--headless") {
        std::process::exit(headless(&args));
    }
    // Wayland desktops (Hyprland, GNOME...) on some GPUs show a blank WebKit window
    // without this. The UI is tiny, so software drawing costs nothing noticeable.
    #[cfg(target_os = "linux")]
    if std::env::var_os("WEBKIT_DISABLE_DMABUF_RENDERER").is_none() {
        std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");
    }
    tauri::Builder::default()
        .setup(|app| {
            let config_dir = app.path().app_config_dir()?;
            let settings_path = config_dir.join("settings.json");
            let settings: Settings = std::fs::read_to_string(&settings_path)
                .ok()
                .and_then(|t| serde_json::from_str(&t).ok())
                .unwrap_or(Settings { key: None, device: None, mode: auto() });
            let engine_dir = app.path().app_local_data_dir()?.join("engine");
            core::stop_leftover(&engine_dir);
            app.manage(AppState {
                core: Mutex::new(Core::new()),
                settings: Mutex::new(settings),
                settings_path,
                engine_dir,
            });
            // Logout, shutdown or `kill`: turn the VPN off cleanly before quitting.
            #[cfg(unix)]
            {
                use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
                let handle = app.handle().clone();
                let mut signals = signal_hook::iterator::Signals::new([SIGTERM, SIGINT, SIGHUP])?;
                std::thread::spawn(move || {
                    if signals.forever().next().is_some() {
                        if let Some(state) = handle.try_state::<AppState>() {
                            state.core.lock().unwrap().stop();
                        }
                        handle.exit(0);
                    }
                });
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_info, auto_setup, import_key, get_key, forget_key, connect, disconnect, set_mode, status
        ])
        .build(tauri::generate_context!())
        .expect("failed to start Ghostwire")
        .run(|app, event| {
            // Closing the app always turns the VPN off cleanly (routes and firewall rules removed).
            if let tauri::RunEvent::Exit = event {
                if let Some(state) = app.try_state::<AppState>() {
                    state.core.lock().unwrap().stop();
                }
            }
        });
}
