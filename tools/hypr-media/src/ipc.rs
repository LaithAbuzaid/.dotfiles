//! Unix socket IPC server/client for instant toggle & streaming Waybar, plus Hyprland monitor IPC.

use crate::mpd;
use crate::state::{format_waybar_json, runtime_dir};
use serde::Deserialize;
use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, SystemTime};

pub enum DaemonRequest {
    Toggle {
        reply: mpsc::SyncSender<()>,
    },
    ReloadTheme {
        reply: mpsc::SyncSender<()>,
    },
    Action {
        action: String,
        value: Option<String>,
        reply: mpsc::SyncSender<bool>,
    },
    SwitchPlaylist {
        playlist: String,
        reply: mpsc::SyncSender<bool>,
    },
    StatusJson {
        reply: mpsc::SyncSender<String>,
    },
    ThemeInfo {
        reply: mpsc::SyncSender<String>,
    },
    WaybarOnce {
        max_len: usize,
        reply: mpsc::SyncSender<String>,
    },
    AddWaybarSubscriber {
        stream: UnixStream,
        max_len: usize,
    },
}

pub fn socket_path() -> PathBuf {
    let dir = runtime_dir();
    if dir == PathBuf::from("/tmp") {
        let uid = unsafe { libc::geteuid() };
        dir.join(format!("hypr-media-{uid}.sock"))
    } else {
        dir.join("hypr-media.sock")
    }
}

pub fn cleanup_socket() {
    let path = socket_path();
    let _ = fs::remove_file(path);
}

pub fn start_ipc_server(tx: async_channel::Sender<DaemonRequest>) -> Result<(), String> {
    let path = socket_path();
    if path.exists() {
        if UnixStream::connect(&path).is_ok() {
            return Err(format!(
                "hypr-media daemon already running on {}",
                path.display()
            ));
        }
        let _ = fs::remove_file(&path);
    }
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }

    let listener = UnixListener::bind(&path)
        .map_err(|e| format!("failed to bind IPC socket {}: {e}", path.display()))?;

    thread::Builder::new()
        .name("ipc-accept".to_string())
        .spawn(move || {
            for incoming in listener.incoming() {
                let Ok(stream) = incoming else { continue };
                let tx_clone = tx.clone();
                thread::Builder::new()
                    .name("ipc-client".to_string())
                    .spawn(move || handle_client(stream, tx_clone))
                    .ok();
            }
        })
        .map_err(|e| format!("failed to spawn IPC thread: {e}"))?;

    Ok(())
}

fn handle_client(mut stream: UnixStream, tx: async_channel::Sender<DaemonRequest>) {
    let _ = stream.set_read_timeout(Some(Duration::from_millis(1500)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(1500)));

    let mut line = String::new();
    {
        let mut reader = BufReader::new(&stream);
        if reader.read_line(&mut line).is_err() {
            return;
        }
    }
    let cmd_line = line.trim();
    if cmd_line.is_empty() {
        return;
    }

    let mut parts = cmd_line.splitn(3, char::is_whitespace);
    let verb = parts.next().unwrap_or("");
    let arg1 = parts.next().map(str::trim).filter(|s| !s.is_empty());
    let arg2 = parts.next().map(str::trim).filter(|s| !s.is_empty());

    match verb {
        "TOGGLE" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::Toggle { reply }).is_ok() {
                let _ = rx.recv_timeout(Duration::from_secs(2));
                let _ = stream.write_all(b"OK\n");
            }
        }
        "RELOAD_THEME" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::ReloadTheme { reply }).is_ok() {
                let _ = rx.recv_timeout(Duration::from_secs(2));
                let _ = stream.write_all(b"OK\n");
            }
        }
        "ACTION" => {
            let action = arg1.unwrap_or("play-pause").to_string();
            let value = arg2.map(ToString::to_string);
            let (reply, rx) = mpsc::sync_channel(1);
            if tx
                .send_blocking(DaemonRequest::Action {
                    action,
                    value,
                    reply,
                })
                .is_ok()
            {
                let ok = rx.recv_timeout(Duration::from_secs(3)).unwrap_or(false);
                let _ = stream.write_all(if ok { b"OK\n" } else { b"ERR\n" });
            }
        }
        "SWITCH_PLAYLIST" => {
            let playlist = arg1.unwrap_or("").to_string();
            let (reply, rx) = mpsc::sync_channel(1);
            if tx
                .send_blocking(DaemonRequest::SwitchPlaylist { playlist, reply })
                .is_ok()
            {
                let ok = rx.recv_timeout(Duration::from_secs(5)).unwrap_or(false);
                let _ = stream.write_all(if ok { b"OK\n" } else { b"ERR\n" });
            }
        }
        "STATUS_JSON" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::StatusJson { reply }).is_ok()
                && let Ok(json) = rx.recv_timeout(Duration::from_secs(2))
            {
                let _ = stream.write_all(json.as_bytes());
                let _ = stream.write_all(b"\n");
            }
        }
        "THEME_INFO" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::ThemeInfo { reply }).is_ok()
                && let Ok(json) = rx.recv_timeout(Duration::from_secs(2))
            {
                let _ = stream.write_all(json.as_bytes());
                let _ = stream.write_all(b"\n");
            }
        }
        "WAYBAR_ONCE" => {
            let max_len = arg1.and_then(|s| s.parse::<usize>().ok()).unwrap_or(34);
            let (reply, rx) = mpsc::sync_channel(1);
            if tx
                .send_blocking(DaemonRequest::WaybarOnce { max_len, reply })
                .is_ok()
                && let Ok(json) = rx.recv_timeout(Duration::from_secs(2))
            {
                let _ = stream.write_all(json.as_bytes());
                let _ = stream.write_all(b"\n");
            }
        }
        "WAYBAR" => {
            let max_len = arg1.and_then(|s| s.parse::<usize>().ok()).unwrap_or(34);
            let _ = stream.set_read_timeout(None);
            let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));
            let _ = tx.send_blocking(DaemonRequest::AddWaybarSubscriber { stream, max_len });
        }
        _ => {
            let _ = stream.write_all(b"ERR unknown command\n");
        }
    }
}

fn send_request(cmd: &str) -> io::Result<String> {
    let mut stream = UnixStream::connect(socket_path())?;
    stream.set_read_timeout(Some(Duration::from_secs(5)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    stream.write_all(cmd.as_bytes())?;
    if !cmd.ends_with('\n') {
        stream.write_all(b"\n")?;
    }
    stream.flush()?;
    let mut resp = String::new();
    stream.read_to_string(&mut resp)?;
    Ok(resp)
}

fn ensure_daemon_started() -> bool {
    let spawned = Command::new("systemctl")
        .args(["--user", "start", "hypr-media.service"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success());

    if !spawned {
        if let Ok(exe) = env::current_exe() {
            let _ = Command::new(exe)
                .arg("daemon")
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn();
        }
    }

    let path = socket_path();
    for _ in 0..30 {
        if UnixStream::connect(&path).is_ok() {
            return true;
        }
        thread::sleep(Duration::from_millis(50));
    }
    false
}

pub fn client_toggle() -> i32 {
    match send_request("TOGGLE") {
        Ok(r) if r.trim() == "OK" => 0,
        _ => {
            if ensure_daemon_started()
                && let Ok(r) = send_request("TOGGLE")
                && r.trim() == "OK"
            {
                return 0;
            }
            1
        }
    }
}

pub fn client_reload_theme() -> i32 {
    match send_request("RELOAD_THEME") {
        Ok(r) if r.trim() == "OK" => 0,
        _ => 1,
    }
}

pub fn client_action(action: &str, value: Option<&str>) -> i32 {
    let cmd = match value {
        Some(v) if !v.is_empty() => format!("ACTION {action} {v}"),
        _ => format!("ACTION {action}"),
    };
    if let Ok(r) = send_request(&cmd) {
        return if r.trim() == "OK" { 0 } else { 1 };
    }
    // Fallback when daemon is not running: direct MPD action
    if let Some(media) = mpd::fetch_mpd_state_once()
        && mpd::perform_mpd_action(action, value, &media)
    {
        return 0;
    }
    1
}

pub fn client_switch_playlist(playlist: &str) -> i32 {
    let cmd = format!("SWITCH_PLAYLIST {playlist}");
    if let Ok(r) = send_request(&cmd) {
        return if r.trim() == "OK" { 0 } else { 1 };
    }
    if mpd::switch_mpd_playlist(playlist) {
        0
    } else {
        1
    }
}

pub fn client_status_json() -> i32 {
    if let Ok(resp) = send_request("STATUS_JSON") {
        print!("{resp}");
        return 0;
    }
    let mpd_only = mpd::fetch_mpd_state_once();
    if let Ok(json) = serde_json::to_string_pretty(&mpd_only) {
        println!("{json}");
        return 0;
    }
    1
}

pub fn client_theme_info() -> i32 {
    match send_request("THEME_INFO") {
        Ok(resp) => {
            print!("{resp}");
            0
        }
        Err(e) => {
            eprintln!("hypr-media daemon unavailable: {e}");
            1
        }
    }
}

fn write_stdout_line(line: &str) -> bool {
    let mut out = io::stdout().lock();
    if out.write_all(line.as_bytes()).is_err() {
        return false;
    }
    if !line.ends_with('\n') && out.write_all(b"\n").is_err() {
        return false;
    }
    out.flush().is_ok()
}

pub fn client_waybar(max_len: usize, once: bool) -> i32 {
    if once {
        if let Ok(resp) = send_request(&format!("WAYBAR_ONCE {max_len}")) {
            let trimmed = resp.trim();
            if !trimmed.is_empty() {
                println!("{trimmed}");
                return 0;
            }
        }
        let mpd_only = mpd::fetch_mpd_state_once();
        println!("{}", format_waybar_json(mpd_only.as_ref(), max_len));
        return 0;
    }

    let mut printed_anything = false;
    let mut last_line = String::new();
    let mut backoff_ms = 200u64;

    loop {
        match UnixStream::connect(socket_path()) {
            Ok(mut stream) => {
                let _ = stream.set_read_timeout(None);
                let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
                if stream
                    .write_all(format!("WAYBAR {max_len}\n").as_bytes())
                    .is_ok()
                    && stream.flush().is_ok()
                {
                    backoff_ms = 200;
                    let mut reader = BufReader::new(stream);
                    let mut line = String::new();
                    loop {
                        line.clear();
                        match reader.read_line(&mut line) {
                            Ok(0) | Err(_) => break,
                            Ok(_) => {
                                let trimmed = line.trim();
                                if trimmed.is_empty() {
                                    continue;
                                }
                                if trimmed != last_line {
                                    if !write_stdout_line(trimmed) {
                                        return 0;
                                    }
                                    last_line = trimmed.to_string();
                                    printed_anything = true;
                                }
                            }
                        }
                    }
                }
            }
            Err(_) => {
                if !printed_anything {
                    let stopped = format_waybar_json(None, max_len);
                    if !write_stdout_line(&stopped) {
                        return 0;
                    }
                    last_line = stopped;
                    printed_anything = true;
                }
            }
        }

        thread::sleep(Duration::from_millis(backoff_ms));
        backoff_ms = (backoff_ms * 2).min(1000);
    }
}

#[derive(Deserialize)]
struct HyprMonitor {
    name: String,
    x: i32,
    y: i32,
    #[serde(default)]
    focused: bool,
}

fn find_hypr_socket() -> Option<PathBuf> {
    let base = runtime_dir().join("hypr");
    if let Ok(sig) = env::var("HYPRLAND_INSTANCE_SIGNATURE") {
        let trimmed = sig.trim();
        if !trimmed.is_empty() {
            let candidate = base.join(trimmed).join(".socket.sock");
            if candidate
                .metadata()
                .is_ok_and(|m| m.file_type().is_socket())
            {
                return Some(candidate);
            }
        }
    }

    let entries = fs::read_dir(base).ok()?;
    let mut best: Option<(SystemTime, PathBuf)> = None;
    for entry in entries.flatten() {
        let sock = entry.path().join(".socket.sock");
        if let Ok(meta) = sock.metadata()
            && meta.file_type().is_socket()
        {
            let mtime = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
            if best.as_ref().is_none_or(|(t, _)| mtime > *t) {
                best = Some((mtime, sock));
            }
        }
    }
    best.map(|(_, p)| p)
}

/// Query focused Hyprland monitor `(name, x, y)` directly via `.socket.sock` (zero subprocesses).
pub fn focused_hyprland_monitor() -> Option<(String, i32, i32)> {
    let sock_path = find_hypr_socket()?;
    let mut stream = UnixStream::connect(sock_path).ok()?;
    let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));
    stream.write_all(b"j/monitors").ok()?;
    let mut raw = String::new();
    stream.read_to_string(&mut raw).ok()?;
    let mons: Vec<HyprMonitor> = serde_json::from_str(&raw).ok()?;
    let focused = mons.into_iter().find(|m| m.focused)?;
    Some((focused.name, focused.x, focused.y))
}
