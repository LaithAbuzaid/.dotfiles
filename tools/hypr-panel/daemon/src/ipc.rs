//! Unix socket IPC server for `hypr-panel` and Hyprland active-monitor query.

use crate::state::runtime_dir;
use serde::Deserialize;
use std::env;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, SystemTime};

pub enum DaemonRequest {
    ToggleMedia {
        reply: mpsc::SyncSender<()>,
    },
    ToggleAudio {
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
    MpdHw {
        cmd: String,
        arg: Option<String>,
        reply: mpsc::SyncSender<bool>,
    },
    SwitchPlaylist {
        playlist: String,
        reply: mpsc::SyncSender<bool>,
    },
    StatusJson {
        reply: mpsc::SyncSender<String>,
    },
    AudioJson {
        reply: mpsc::SyncSender<String>,
    },
    ThemeInfo {
        reply: mpsc::SyncSender<String>,
    },
    LayoutInfo {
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
        dir.join(format!("hypr-panel-{uid}.sock"))
    } else {
        dir.join("hypr-panel.sock")
    }
}

pub fn cleanup_socket() {
    let _ = fs::remove_file(socket_path());
}

pub fn start_ipc_server(tx: async_channel::Sender<DaemonRequest>) -> Result<(), String> {
    let path = socket_path();
    if path.exists() {
        if UnixStream::connect(&path).is_ok() {
            return Err(format!(
                "hypr-panel daemon already running on {}",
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
        "TOGGLE_MEDIA" | "TOGGLE" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::ToggleMedia { reply }).is_ok() {
                let _ = rx.recv_timeout(Duration::from_secs(2));
                let _ = stream.write_all(b"OK\n");
            }
        }
        "TOGGLE_AUDIO" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::ToggleAudio { reply }).is_ok() {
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
        "MPD_VOL" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx
                .send_blocking(DaemonRequest::MpdHw {
                    cmd: "vol".to_string(),
                    arg: arg1.map(ToString::to_string),
                    reply,
                })
                .is_ok()
            {
                let ok = rx.recv_timeout(Duration::from_secs(3)).unwrap_or(false);
                let _ = stream.write_all(if ok { b"OK\n" } else { b"ERR\n" });
            }
        }
        "MPD_TOGGLE" | "MPD_NEXT" | "MPD_PREV" => {
            let cmd = match verb {
                "MPD_TOGGLE" => "toggle",
                "MPD_NEXT" => "next",
                _ => "prev",
            }
            .to_string();
            let (reply, rx) = mpsc::sync_channel(1);
            if tx
                .send_blocking(DaemonRequest::MpdHw {
                    cmd,
                    arg: None,
                    reply,
                })
                .is_ok()
            {
                let ok = rx.recv_timeout(Duration::from_secs(4)).unwrap_or(false);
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
        "AUDIO_JSON" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::AudioJson { reply }).is_ok()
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
        "LAYOUT_INFO" => {
            let (reply, rx) = mpsc::sync_channel(1);
            if tx.send_blocking(DaemonRequest::LayoutInfo { reply }).is_ok()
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
