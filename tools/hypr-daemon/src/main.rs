mod config;
mod hypr;
mod nvml;
mod show_desktop;
mod signal;
mod submap;

use crate::config::Config;
use crate::hypr::{HyprSockets, daemon_socket_path, gamemode_state_path};
use crate::nvml::{NvmlHandle, offline_waybar_json, paused_waybar_json};
use crate::signal::SignalWatcher;
use crate::submap::{SubmapSync, is_trigger_event};
use serde_json::Value;
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::process::Command;
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

struct SharedState {
    auto_active: bool,
    manual_active: bool,
    gamemode_active: bool,
    gpu_json: String,
    gm_subs: Vec<UnixStream>,
    gpu_subs: Vec<UnixStream>,
    shutting_down: bool,
}

impl SharedState {
    fn new() -> Self {
        Self {
            auto_active: false,
            manual_active: false,
            gamemode_active: false,
            gpu_json: offline_waybar_json(),
            gm_subs: Vec::new(),
            gpu_subs: Vec::new(),
            shutting_down: false,
        }
    }

    fn gamemode_waybar_json(&self) -> String {
        if self.gamemode_active {
            let reason = match (self.auto_active, self.manual_active) {
                (true, true) => "Auto + Manual",
                (true, false) => "Auto (game detected)",
                (false, true) => "Manual",
                (false, false) => "",
            };
            serde_json::json!({
                "text": "󰊴 GAME",
                "tooltip": format!("Game Mode ACTIVE ({reason})\nAnimations/blur/shadows off · Click to restore"),
                "class": "active",
            })
            .to_string()
        } else {
            serde_json::json!({
                "text": "",
                "tooltip": "Game Mode inactive (click or Super+Shift+G)",
                "class": "inactive",
            })
            .to_string()
        }
    }
}

type Shared = Arc<(Mutex<SharedState>, Condvar)>;

fn broadcast_line(subs: &mut Vec<UnixStream>, line: &str) {
    let payload = format!("{line}\n");
    subs.retain_mut(|stream| stream.write_all(payload.as_bytes()).is_ok());
}

fn write_state_file(active: bool) {
    let path = gamemode_state_path();
    if active {
        if let Some(parent) = path.parent() {
            let tmp = parent.join(".hypr-gamemode.state.tmp");
            if fs::write(&tmp, b"1\n").is_ok() {
                let _ = fs::rename(&tmp, &path);
                return;
            }
        }
        let _ = fs::write(&path, b"1\n");
    } else {
        let _ = fs::remove_file(&path);
    }
}

fn run_hook(cmd: &Option<String>) {
    if let Some(cmd) = cmd {
        match Command::new("sh").arg("-c").arg(cmd).status() {
            Ok(st) if st.success() => {}
            Ok(st) => eprintln!("hypr-daemon: hook exited with {st}: {cmd}"),
            Err(err) => eprintln!("hypr-daemon: failed to execute hook '{cmd}': {err}"),
        }
    }
}

fn send_notify(summary: &str, body: &str) {
    let _ = Command::new("notify-send")
        .args(["-a", "hypr-daemon", "-u", "low", "-t", "2200", summary, body])
        .spawn();
}

struct Daemon {
    cfg: Config,
    socks: HyprSockets,
    windows: HashMap<String, String>,
    submap: SubmapSync,
    shared: Shared,
}

impl Daemon {
    fn new(cfg: Config, socks: HyprSockets, shared: Shared) -> Self {
        Self {
            cfg,
            socks,
            windows: HashMap::new(),
            submap: SubmapSync::default(),
            shared,
        }
    }

    fn game_window_count(&self) -> usize {
        self.windows
            .values()
            .filter(|cls| self.cfg.is_game_class(cls))
            .count()
    }

    fn seed_from_hyprland(&mut self) {
        self.windows.clear();
        if let Ok(raw) = self.socks.request("j/clients")
            && let Ok(Value::Array(arr)) = serde_json::from_str::<Value>(&raw)
        {
            for item in arr {
                let Some(addr) = item.get("address").and_then(Value::as_str) else {
                    continue;
                };
                let cls = item
                    .get("class")
                    .or_else(|| item.get("initialClass"))
                    .and_then(Value::as_str)
                    .unwrap_or("");
                self.windows
                    .insert(normalize_addr(addr).to_string(), cls.to_string());
            }
        }
        let auto_now = self.game_window_count() > 0;
        self.apply_auto_state(auto_now, false);
        self.submap.sync(&self.socks);
    }

    fn apply_auto_state(&mut self, auto_now: bool, notify: bool) {
        let mut st = self.shared.0.lock().unwrap();
        st.auto_active = auto_now;
        drop(st);
        self.sync_gamemode(notify);
    }

    fn set_manual_state(&mut self, manual_now: bool, notify: bool) {
        let mut st = self.shared.0.lock().unwrap();
        st.manual_active = manual_now;
        drop(st);
        self.sync_gamemode(notify);
    }

    fn toggle_manual(&mut self, notify: bool) -> bool {
        let mut st = self.shared.0.lock().unwrap();
        st.manual_active = !st.manual_active;
        let new_manual = st.manual_active;
        if !new_manual && st.auto_active {
            // Explicit manual off overrides active session until windows change.
            st.auto_active = false;
        }
        drop(st);
        self.sync_gamemode(notify);
        new_manual
    }

    fn sync_gamemode(&self, notify: bool) {
        let (transition, effective_after, paused_json, gm_json) = {
            let mut st = self.shared.0.lock().unwrap();
            let want = st.auto_active || st.manual_active;
            let was = st.gamemode_active;
            if want == was {
                let gm_json = st.gamemode_waybar_json();
                broadcast_line(&mut st.gm_subs, &gm_json);
                return;
            }
            st.gamemode_active = want;
            let paused_json = if want {
                let p = paused_waybar_json();
                st.gpu_json = p.clone();
                Some(p)
            } else {
                None
            };
            let gm_json = st.gamemode_waybar_json();
            (Some(want), want, paused_json, gm_json)
        };

        let Some(entering) = transition else {
            return;
        };

        if entering {
            if let Err(err) = self.socks.batch_owned(&self.cfg.enter_commands) {
                eprintln!("hypr-daemon: enter_commands IPC error: {err}");
            }
            write_state_file(true);
            run_hook(&self.cfg.on_enter);
            if notify {
                send_notify("Game Mode ON", "Animations, blur, shadows and GPU telemetry paused");
            }
        } else {
            if let Err(err) = self.socks.request(&self.cfg.exit_command) {
                eprintln!("hypr-daemon: exit_command IPC error: {err}");
            }
            write_state_file(false);
            run_hook(&self.cfg.on_exit);
            if notify {
                send_notify("Game Mode OFF", "Desktop effects and GPU telemetry restored");
            }
        }

        // Push Waybar updates and wake NVML worker immediately.
        {
            let mut st = self.shared.0.lock().unwrap();
            broadcast_line(&mut st.gm_subs, &gm_json);
            if let Some(p) = paused_json {
                broadcast_line(&mut st.gpu_subs, &p);
            }
            let _ = effective_after;
        }
        self.shared.1.notify_all();
    }

    fn handle_event_line(&mut self, line: &str) {
        let Some((event, data)) = line.split_once(">>") else {
            return;
        };
        let mut game_changed = false;
        match event {
            "openwindow" => {
                let mut parts = data.splitn(4, ',');
                if let (Some(addr), Some(_ws), Some(cls)) =
                    (parts.next(), parts.next(), parts.next())
                {
                    let norm = normalize_addr(addr).to_string();
                    let new_cls = cls.to_string();
                    let was_game = self
                        .windows
                        .insert(norm, new_cls.clone())
                        .is_some_and(|old| self.cfg.is_game_class(&old));
                    let is_game = self.cfg.is_game_class(&new_cls);
                    if was_game != is_game {
                        game_changed = true;
                    }
                }
            }
            "closewindow" => {
                let norm = normalize_addr(data);
                if let Some(old_cls) = self.windows.remove(norm)
                    && self.cfg.is_game_class(&old_cls)
                {
                    game_changed = true;
                }
            }
            "windowtitlev2" => {
                let mut parts = data.splitn(2, ',');
                if let (Some(addr), Some(_title)) = (parts.next(), parts.next()) {
                    let norm = normalize_addr(addr);
                    if !self.windows.contains_key(norm) {
                        self.seed_from_hyprland();
                        return;
                    }
                }
            }
            _ => {}
        }

        if game_changed {
            let auto_now = self.game_window_count() > 0;
            self.apply_auto_state(auto_now, true);
        }

        if is_trigger_event(event) || event == "configreloaded" {
            self.submap.sync(&self.socks);
        }
    }

    fn handle_ipc_request(&mut self, mut stream: UnixStream) {
        let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
        let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));
        let mut line = String::new();
        let mut reader = BufReader::new(stream.try_clone().unwrap());
        if reader.read_line(&mut line).is_err() {
            return;
        }
        let cmd = line.trim();
        match cmd {
            "SUBSCRIBE_GAMEMODE" => {
                let mut st = self.shared.0.lock().unwrap();
                let init = format!("{}\n", st.gamemode_waybar_json());
                if stream.write_all(init.as_bytes()).is_ok() {
                    let _ = stream.set_nonblocking(true);
                    st.gm_subs.push(stream);
                }
            }
            "SUBSCRIBE_GPU" => {
                let mut st = self.shared.0.lock().unwrap();
                let init = format!("{}\n", st.gpu_json);
                if stream.write_all(init.as_bytes()).is_ok() {
                    let _ = stream.set_nonblocking(true);
                    st.gpu_subs.push(stream);
                }
            }
            "GAMEMODE_TOGGLE" => {
                self.toggle_manual(true);
                let active = self.shared.0.lock().unwrap().gamemode_active;
                let _ = writeln!(stream, "{}", if active { "on" } else { "off" });
            }
            "GAMEMODE_ON" => {
                self.set_manual_state(true, true);
                let _ = writeln!(stream, "on");
            }
            "GAMEMODE_OFF" => {
                {
                    let mut st = self.shared.0.lock().unwrap();
                    st.auto_active = false;
                    st.manual_active = false;
                }
                self.sync_gamemode(true);
                let _ = writeln!(stream, "off");
            }
            "GAMEMODE_STATUS" => {
                let st = self.shared.0.lock().unwrap();
                let _ = writeln!(stream, "{}", if st.gamemode_active { "on" } else { "off" });
            }
            "STATUS" => {
                let st = self.shared.0.lock().unwrap();
                let out = serde_json::json!({
                    "gamemode_active": st.gamemode_active,
                    "auto_active": st.auto_active,
                    "manual_active": st.manual_active,
                    "gpu_json": st.gpu_json,
                    "windows_tracked": self.windows.len(),
                });
                let _ = writeln!(stream, "{out}");
            }
            "PING" => {
                let _ = writeln!(stream, "PONG");
            }
            _ => {
                let _ = writeln!(stream, "ERR unknown command");
            }
        }
    }

    fn cleanup(&mut self) {
        let was_active = {
            let mut st = self.shared.0.lock().unwrap();
            st.shutting_down = true;
            st.auto_active = false;
            st.manual_active = false;
            st.gamemode_active
        };
        self.shared.1.notify_all();
        if was_active {
            let _ = self.socks.request(&self.cfg.exit_command);
            write_state_file(false);
            run_hook(&self.cfg.on_exit);
        }
    }
}

fn spawn_nvml_worker(shared: Shared) -> thread::JoinHandle<()> {
    thread::Builder::new()
        .name("nvml-telemetry".into())
        .spawn(move || {
            let mut nvml = NvmlHandle::open();
            loop {
                let (paused, shutting_down) = {
                    let mut st = shared.0.lock().unwrap();
                    while !st.shutting_down && st.gamemode_active {
                        st = shared.1.wait(st).unwrap();
                    }
                    (st.gamemode_active, st.shutting_down)
                };
                if shutting_down {
                    break;
                }
                if paused {
                    continue;
                }

                if nvml.is_none() {
                    nvml = NvmlHandle::open();
                }

                let json = match nvml.as_ref().and_then(|h| h.sample()) {
                    Some(sample) => sample.to_waybar_json(),
                    None => {
                        nvml = None;
                        offline_waybar_json()
                    }
                };

                {
                    let mut st = shared.0.lock().unwrap();
                    if !st.gamemode_active {
                        st.gpu_json = json;
                        let msg = st.gpu_json.clone();
                        broadcast_line(&mut st.gpu_subs, &msg);
                    }
                }

                let st = shared.0.lock().unwrap();
                if st.shutting_down {
                    break;
                }
                if !st.gamemode_active {
                    let _ = shared.1.wait_timeout(st, Duration::from_secs(8)).unwrap();
                }
            }
        })
        .expect("spawn nvml worker")
}

fn normalize_addr(addr: &str) -> &str {
    addr.trim().strip_prefix("0x").unwrap_or(addr.trim())
}

fn connect_hyprland_blocking(signals: &SignalWatcher) -> Option<HyprSockets> {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        if let Ok(socks) = HyprSockets::discover()
            && socks.connect_events().is_ok()
        {
            return Some(socks);
        }
        if Instant::now() >= deadline {
            return None;
        }
        let mut pfd = libc::pollfd {
            fd: signals.raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let rc = unsafe { libc::poll(&mut pfd, 1, 200) };
        if rc > 0 && (pfd.revents & libc::POLLIN) != 0 {
            return None;
        }
    }
}

fn run_daemon() -> i32 {
    let signals = match SignalWatcher::install() {
        Ok(s) => s,
        Err(err) => {
            eprintln!("hypr-daemon: signal watcher failed: {err}");
            return 1;
        }
    };
    let Some(socks) = connect_hyprland_blocking(&signals) else {
        eprintln!("hypr-daemon: Hyprland sockets unavailable");
        return 1;
    };

    let sock_path = daemon_socket_path();
    let _ = fs::remove_file(&sock_path);
    let listener = match UnixListener::bind(&sock_path) {
        Ok(l) => l,
        Err(err) => {
            eprintln!("hypr-daemon: cannot bind {}: {err}", sock_path.display());
            return 1;
        }
    };
    let _ = listener.set_nonblocking(true);

    // Clear stale gamemode state on startup before re-evaluating live clients.
    write_state_file(false);

    let cfg = Config::load();
    let shared: Shared = Arc::new((Mutex::new(SharedState::new()), Condvar::new()));
    let nvml_handle = spawn_nvml_worker(shared.clone());

    let mut daemon = Daemon::new(cfg, socks.clone(), shared);
    daemon.seed_from_hyprland();

    'outer: loop {
        let mut event_stream = match daemon.socks.connect_events() {
            Ok(s) => s,
            Err(_) => {
                thread::sleep(Duration::from_millis(250));
                continue;
            }
        };

        let mut buf = [0u8; 8192];
        let mut pending = String::new();

        loop {
            let mut pfds = [
                libc::pollfd {
                    fd: signals.raw_fd(),
                    events: libc::POLLIN,
                    revents: 0,
                },
                libc::pollfd {
                    fd: event_stream.as_raw_fd(),
                    events: libc::POLLIN,
                    revents: 0,
                },
                libc::pollfd {
                    fd: listener.as_raw_fd(),
                    events: libc::POLLIN,
                    revents: 0,
                },
            ];

            let rc = unsafe { libc::poll(pfds.as_mut_ptr(), pfds.len() as libc::nfds_t, -1) };
            if rc < 0 {
                let err = std::io::Error::last_os_error();
                if err.kind() == std::io::ErrorKind::Interrupted {
                    continue;
                }
                break;
            }

            if (pfds[0].revents & libc::POLLIN) != 0 {
                break 'outer;
            }

            if (pfds[2].revents & libc::POLLIN) != 0 {
                while let Ok((stream, _)) = listener.accept() {
                    let _ = stream.set_nonblocking(false);
                    daemon.handle_ipc_request(stream);
                }
            }

            if (pfds[1].revents & (libc::POLLIN | libc::POLLHUP | libc::POLLERR)) != 0 {
                loop {
                    match event_stream.read(&mut buf) {
                        Ok(0) => {
                            if !pending.is_empty() {
                                let rem = std::mem::take(&mut pending);
                                daemon.handle_event_line(&rem);
                            }
                            break;
                        }
                        Ok(n) => {
                            pending.push_str(&String::from_utf8_lossy(&buf[..n]));
                            while let Some(nl) = pending.find('\n') {
                                let line: String = pending.drain(..=nl).collect();
                                daemon.handle_event_line(line.trim_end_matches(&['\r', '\n'][..]));
                            }
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => break,
                        Err(_) => break,
                    }
                }
                if (pfds[1].revents & (libc::POLLHUP | libc::POLLERR)) != 0 {
                    break;
                }
            }
        }

        thread::sleep(Duration::from_millis(250));
        daemon.seed_from_hyprland();
    }

    daemon.cleanup();
    let _ = fs::remove_file(&sock_path);
    let _ = nvml_handle.join();
    0
}

fn ipc_oneshot(cmd: &str) -> Result<String, ()> {
    let mut stream = UnixStream::connect(daemon_socket_path()).map_err(|_| ())?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    writeln!(stream, "{cmd}").map_err(|_| ())?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).map_err(|_| ())?;
    Ok(line.trim().to_string())
}

fn write_stdout_line(line: &str) -> bool {
    let mut out = std::io::stdout().lock();
    writeln!(out, "{line}").is_ok() && out.flush().is_ok()
}

fn stream_waybar(cmd: &str, once: bool, fallback: impl Fn() -> String) -> i32 {
    if once {
        if let Ok(line) = ipc_oneshot(cmd)
            && !line.is_empty()
        {
            let _ = write_stdout_line(&line);
            return 0;
        }
        let _ = write_stdout_line(&fallback());
        return 0;
    }

    let mut printed_any = false;
    loop {
        if let Ok(mut stream) = UnixStream::connect(daemon_socket_path())
            && writeln!(stream, "{cmd}").is_ok()
        {
            let reader = BufReader::new(stream);
            for line in reader.lines().map_while(Result::ok) {
                let trimmed = line.trim();
                if !trimmed.is_empty() {
                    if !write_stdout_line(trimmed) {
                        return 0;
                    }
                    printed_any = true;
                }
            }
        }
        if !printed_any && !write_stdout_line(&fallback()) {
            return 0;
        }
        thread::sleep(Duration::from_secs(2));
    }
}

fn fallback_gamemode_json() -> String {
    let active = gamemode_state_path().exists();
    if active {
        serde_json::json!({
            "text": "󰊴 GAME",
            "tooltip": "Game Mode ACTIVE",
            "class": "active",
        })
        .to_string()
    } else {
        serde_json::json!({
            "text": "",
            "tooltip": "Game Mode inactive (click or Super+Shift+G)",
            "class": "inactive",
        })
        .to_string()
    }
}

fn fallback_gpu_json() -> String {
    if gamemode_state_path().exists() {
        return paused_waybar_json();
    }
    NvmlHandle::open()
        .and_then(|h| h.sample())
        .map(nvml::GpuSample::to_waybar_json)
        .unwrap_or_else(offline_waybar_json)
}

fn main() {
    unsafe {
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }
    let args: Vec<String> = std::env::args().collect();
    let code = match args.get(1).map(String::as_str) {
        None | Some("daemon") => run_daemon(),
        Some("gamemode") => {
            let sub = args.get(2).map(String::as_str).unwrap_or("status");
            let ipc = match sub {
                "toggle" => "GAMEMODE_TOGGLE",
                "on" => "GAMEMODE_ON",
                "off" => "GAMEMODE_OFF",
                "status" => "GAMEMODE_STATUS",
                _ => {
                    eprintln!("Usage: hypr-daemon gamemode <toggle|on|off|status>");
                    std::process::exit(2);
                }
            };
            match ipc_oneshot(ipc) {
                Ok(reply) => {
                    println!("{reply}");
                    0
                }
                Err(()) => {
                    eprintln!("hypr-daemon: daemon socket unreachable");
                    1
                }
            }
        }
        Some("waybar-gamemode") => {
            let once = args.iter().any(|a| a == "--once");
            stream_waybar("SUBSCRIBE_GAMEMODE", once, fallback_gamemode_json)
        }
        Some("waybar-gpu") => {
            let once = args.iter().any(|a| a == "--once");
            stream_waybar("SUBSCRIBE_GPU", once, fallback_gpu_json)
        }
        Some("show-desktop") => {
            let dry_run = args.iter().any(|a| a == "--dry-run");
            show_desktop::run(dry_run)
        }
        Some("status") => match ipc_oneshot("STATUS") {
            Ok(reply) => {
                println!("{reply}");
                0
            }
            Err(()) => {
                eprintln!("hypr-daemon: not running");
                1
            }
        },
        _ => {
            eprintln!(
                "Usage: hypr-daemon [daemon | gamemode <toggle|on|off|status> | waybar-gamemode [--once] | waybar-gpu [--once] | show-desktop [--dry-run] | status]"
            );
            2
        }
    };
    std::process::exit(code);
}
