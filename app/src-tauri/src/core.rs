//! Runs the VPN engine (sing-box, shipped next to the app as `ghostwire-core`)
//! and reads live status from its local control API.

use serde::Serialize;
use serde_json::Value;
use std::fs::{self, File};
use std::io::{BufRead, BufReader};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Default)]
struct Traffic {
    up: u64,
    down: u64,
    total_up: u64,
    total_down: u64,
}

#[derive(Serialize, Clone, Default)]
pub struct Status {
    pub state: String,         // "off" | "connecting" | "on" | "error"
    pub route: Option<String>, // path in use: "hysteria2" | "reality"
    pub mode: String,          // what the user picked: "auto" | "hysteria2" | "reality"
    pub up: u64,               // bytes per second
    pub down: u64,
    pub total_up: u64,
    pub total_down: u64,
    pub ping: Option<u64>, // ms, measured by the engine's health check
    pub seconds: u64,      // time connected
    pub error: Option<String>,
}

pub struct Core {
    child: Option<Child>,
    port: u16,
    secret: String,
    log: PathBuf,
    started: Option<Instant>,
    traffic: Arc<Mutex<Traffic>>,
    generation: Arc<AtomicU64>, // stops old traffic readers after a reconnect
    last_error: Option<String>,
}

impl Core {
    pub fn new() -> Self {
        Core {
            child: None,
            port: 0,
            secret: String::new(),
            log: PathBuf::new(),
            started: None,
            traffic: Arc::new(Mutex::new(Traffic::default())),
            generation: Arc::new(AtomicU64::new(0)),
            last_error: None,
        }
    }

    /// A free local port and a random secret for the control API.
    pub fn prepare() -> (u16, String) {
        let port = TcpListener::bind("127.0.0.1:0")
            .and_then(|l| l.local_addr())
            .map(|a| a.port())
            .unwrap_or(19190);
        let mut buf = [0u8; 16];
        getrandom::getrandom(&mut buf).expect("no system randomness");
        (port, buf.iter().map(|b| format!("{b:02x}")).collect())
    }

    pub fn is_running(&mut self) -> bool {
        match self.child.as_mut().map(|c| c.try_wait()) {
            Some(Ok(None)) => true,
            Some(_) => {
                // It stopped by itself: keep the reason for the UI.
                if self.last_error.is_none() {
                    self.last_error = Some(explain(&tail(&self.log)));
                }
                self.child = None;
                self.started = None;
                false
            }
            None => false,
        }
    }

    pub fn start(&mut self, config: &Value, port: u16, secret: &str, dir: &Path) -> Result<(), String> {
        self.stop();
        fs::create_dir_all(dir).map_err(|e| format!("Can't create {}: {e}", dir.display()))?;
        let cfg_path = dir.join("run.json");
        write_private(&cfg_path, &serde_json::to_string_pretty(config).unwrap_or_default())?;
        self.log = dir.join("core.log");
        let log = File::create(&self.log).map_err(|e| e.to_string())?;
        let mut cmd = Command::new(core_path());
        cmd.arg("run").arg("-c").arg(&cfg_path).arg("-D").arg(dir)
            .stdin(Stdio::null())
            .stdout(log.try_clone().map_err(|e| e.to_string())?)
            .stderr(log);
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW: no black console box
        }
        let child = cmd.spawn().map_err(|e| {
            format!("Couldn't start the VPN engine ({}): {e}", core_path().display())
        })?;
        #[cfg(windows)]
        tie_to_app(&child);
        let _ = fs::write(dir.join("engine.pid"), child.id().to_string());
        self.child = Some(child);
        self.port = port;
        self.secret = secret.to_string();
        self.last_error = None;
        *self.traffic.lock().unwrap() = Traffic::default();

        // Wait until the engine answers (or dies), up to 8 s.
        let deadline = Instant::now() + Duration::from_secs(8);
        while Instant::now() < deadline {
            if !self.is_running() {
                return Err(self.last_error.clone().unwrap_or_else(|| "The VPN engine stopped.".into()));
            }
            if self.api_get("/version").is_ok() {
                self.started = Some(Instant::now());
                self.watch_traffic();
                return Ok(());
            }
            thread::sleep(Duration::from_millis(150));
        }
        self.stop();
        Err("The VPN engine didn't start in time.".into())
    }

    pub fn stop(&mut self) {
        self.generation.fetch_add(1, Ordering::SeqCst);
        if let Some(mut child) = self.child.take() {
            // Ask politely first so it removes its routes and firewall rules.
            #[cfg(unix)]
            unsafe {
                libc::kill(child.id() as i32, libc::SIGTERM);
            }
            #[cfg(unix)]
            for _ in 0..30 {
                if matches!(child.try_wait(), Ok(Some(_))) {
                    break;
                }
                thread::sleep(Duration::from_millis(100));
            }
            let _ = child.kill();
            let _ = child.wait();
        }
        if let Some(dir) = self.log.parent() {
            let _ = fs::remove_file(dir.join("engine.pid"));
        }
        self.started = None;
    }

    pub fn set_mode(&self, mode: &str) -> Result<(), String> {
        let body = serde_json::json!({ "name": mode });
        ureq::put(&format!("http://127.0.0.1:{}/proxies/proxy", self.port))
            .set("Authorization", &format!("Bearer {}", self.secret))
            .timeout(Duration::from_secs(2))
            .send_json(body)
            .map(|_| ())
            .map_err(|e| format!("Couldn't switch: {e}"))
    }

    pub fn status(&mut self, mode: &str) -> Status {
        let mut st = Status { mode: mode.to_string(), ..Default::default() };
        if !self.is_running() {
            st.state = if self.last_error.is_some() { "error" } else { "off" }.into();
            st.error = self.last_error.clone();
            return st;
        }
        {
            let t = self.traffic.lock().unwrap();
            (st.up, st.down, st.total_up, st.total_down) = (t.up, t.down, t.total_up, t.total_down);
        }
        st.seconds = self.started.map(|s| s.elapsed().as_secs()).unwrap_or(0);
        // Which path is carrying traffic right now?
        let mut now = self.api_get("/proxies/proxy").ok().and_then(|v| v["now"].as_str().map(String::from));
        if now.as_deref() == Some("auto") {
            now = self.api_get("/proxies/auto").ok().and_then(|v| v["now"].as_str().map(String::from));
        }
        if let Some(route) = &now {
            st.ping = self
                .api_get(&format!("/proxies/{route}"))
                .ok()
                .and_then(|v| v["history"].as_array().and_then(|h| h.last().cloned()))
                .and_then(|h| h["delay"].as_u64())
                .filter(|d| *d > 0);
        }
        st.state = if now.is_some() && (st.ping.is_some() || st.total_down > 0) { "on" } else { "connecting" }.into();
        st.route = now;
        st
    }

    fn api_get(&self, path: &str) -> Result<Value, String> {
        ureq::get(&format!("http://127.0.0.1:{}{path}", self.port))
            .set("Authorization", &format!("Bearer {}", self.secret))
            .timeout(Duration::from_secs(2))
            .call()
            .map_err(|e| e.to_string())?
            .into_json::<Value>()
            .map_err(|e| e.to_string())
    }

    /// The engine streams {"up":..,"down":..} once a second; keep the latest and the totals.
    fn watch_traffic(&self) {
        let (port, secret) = (self.port, self.secret.clone());
        let traffic = self.traffic.clone();
        let generation = self.generation.clone();
        let mine = generation.load(Ordering::SeqCst);
        thread::spawn(move || {
            let resp = ureq::get(&format!("http://127.0.0.1:{port}/traffic"))
                .set("Authorization", &format!("Bearer {secret}"))
                .call();
            let Ok(resp) = resp else { return };
            for line in BufReader::new(resp.into_reader()).lines() {
                if generation.load(Ordering::SeqCst) != mine {
                    break;
                }
                let Ok(line) = line else { break };
                if let Ok(v) = serde_json::from_str::<Value>(&line) {
                    let (up, down) = (v["up"].as_u64().unwrap_or(0), v["down"].as_u64().unwrap_or(0));
                    let mut t = traffic.lock().unwrap();
                    t.up = up;
                    t.down = down;
                    t.total_up += up;
                    t.total_down += down;
                }
            }
        });
    }
}

/// If the app crashed while connected, its engine may still be running: stop it.
pub fn stop_leftover(dir: &Path) {
    let pidfile = dir.join("engine.pid");
    let Some(pid) = fs::read_to_string(&pidfile).ok().and_then(|t| t.trim().parse::<i32>().ok()) else { return };
    let _ = fs::remove_file(&pidfile);
    #[cfg(unix)]
    {
        // Only if that pid really is our engine (pids get reused).
        let comm = fs::read_to_string(format!("/proc/{pid}/comm")).unwrap_or_default();
        if matches!(comm.trim(), "ghostwire-core" | "sing-box") {
            unsafe { libc::kill(pid, libc::SIGTERM) };
            for _ in 0..30 {
                if !Path::new(&format!("/proc/{pid}")).exists() {
                    break;
                }
                thread::sleep(Duration::from_millis(100));
            }
        }
    }
    #[cfg(windows)]
    let _ = pid; // Windows ends the engine with the app (see tie_to_app).
}

/// Windows: put the engine in a job that Windows kills when the app's process ends,
/// even if the app crashes, so the VPN can never be left running on its own.
#[cfg(windows)]
fn tie_to_app(child: &Child) {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };
    unsafe {
        let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if job.is_null() {
            return;
        }
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            &info as *const _ as *const std::ffi::c_void,
            std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        );
        AssignProcessToJobObject(job, child.as_raw_handle() as _);
        // The job handle stays open until the app exits; then Windows ends the engine.
    }
}

/// The engine ships next to the app. During development, `GHOSTWIRE_CORE` or a
/// `sing-box` on PATH works too.
pub fn core_path() -> PathBuf {
    if let Ok(p) = std::env::var("GHOSTWIRE_CORE") {
        return PathBuf::from(p);
    }
    let name = if cfg!(windows) { "ghostwire-core.exe" } else { "ghostwire-core" };
    if let Some(dir) = std::env::current_exe().ok().and_then(|e| e.parent().map(Path::to_path_buf)) {
        if dir.join(name).exists() {
            return dir.join(name);
        }
    }
    PathBuf::from(if cfg!(windows) { "sing-box.exe" } else { "sing-box" })
}

fn write_private(path: &Path, text: &str) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let mut f = fs::OpenOptions::new()
            .write(true).create(true).truncate(true).mode(0o600)
            .open(path).map_err(|e| e.to_string())?;
        f.write_all(text.as_bytes()).map_err(|e| e.to_string())
    }
    #[cfg(not(unix))]
    {
        fs::write(path, text).map_err(|e| e.to_string())
    }
}

pub fn save_private(path: &Path, text: &str) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    write_private(path, text)
}

fn tail(log: &Path) -> String {
    let text = fs::read_to_string(log).unwrap_or_default();
    let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    let pick = lines.iter().rev().find(|l| l.contains("FATAL") || l.contains("ERROR")).or(lines.last());
    pick.map(|l| strip_ansi(l)).unwrap_or_default()
}

fn strip_ansi(s: &str) -> String {
    let mut out = String::new();
    let mut esc = false;
    for c in s.chars() {
        match (esc, c) {
            (false, '\x1b') => esc = true,
            (true, 'm') => esc = false,
            (true, _) => {}
            _ => out.push(c),
        }
    }
    out
}

/// Engine errors in plain words.
fn explain(raw: &str) -> String {
    let low = raw.to_lowercase();
    if low.contains("operation not permitted") || low.contains("permission denied") || low.contains("access is denied") {
        if cfg!(windows) {
            "Ghostwire needs to run as administrator to create the VPN.".into()
        } else {
            "Ghostwire needs network permission once. Run the installer: sudo bash install.sh".into()
        }
    } else if low.contains("address already in use") || low.contains("file exists") {
        "Another VPN is still running. Turn it off and try again.".into()
    } else if raw.is_empty() {
        "The VPN engine stopped.".into()
    } else {
        format!("The VPN engine stopped: {}", raw.chars().rev().take(180).collect::<String>().chars().rev().collect::<String>())
    }
}
