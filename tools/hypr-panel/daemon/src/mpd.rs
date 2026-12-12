//! Zero-polling MPD TCP client: persistent `idle` watcher, commands, hardware knob controls, playlist switcher, and native cover art.

use crate::state::{
    Backend, LoopMode, MediaState, PlaybackStatus, SWITCHER_PLAYLISTS, expand_tilde_and_home,
    home_dir, read_active_playlist_state, write_active_playlist_state, xdg_config_home,
    xdg_data_home,
};
use std::collections::{HashMap, HashSet};
use std::env;
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::thread;
use std::time::{Duration, Instant};

const MPD_TIMEOUT: Duration = Duration::from_millis(1500);
const MAX_ART_BYTES: usize = 12 * 1024 * 1024;
const SWITCH_LOCK_PATH: &str = "/tmp/mpd-switch-playlist.lock";
const COVER_STEMS: [&str; 3] = ["cover", "folder", "front"];
const COVER_EXTS: [&str; 4] = ["jpg", "jpeg", "png", "webp"];

#[derive(Debug, Clone)]
enum MpdEndpoint {
    Tcp { host: String, port: u16 },
    Unix(PathBuf),
}

#[derive(Debug, Clone)]
struct MpdConfig {
    endpoint: MpdEndpoint,
    mpd_auth: Option<String>,
    music_dir: PathBuf,
    playlist_dir: PathBuf,
}

fn read_mpd_conf_value(key: &str) -> Option<PathBuf> {
    let conf_path = xdg_config_home().join("mpd/mpd.conf");
    let text = fs::read_to_string(conf_path).ok()?;
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix(key) {
            if !rest.starts_with(|c: char| c.is_whitespace()) {
                continue;
            }
            let val = rest.trim();
            if let Some(inner) = val.strip_prefix('"').and_then(|s| s.split('"').next()) {
                return Some(expand_tilde_and_home(inner));
            }
        }
    }
    None
}

fn resolve_mpd_config() -> &'static MpdConfig {
    static CONFIG: OnceLock<MpdConfig> = OnceLock::new();
    CONFIG.get_or_init(|| {
        let raw_host = env::var("MPD_HOST").unwrap_or_else(|_| "127.0.0.1".to_string());
        let (mpd_auth, host_part) = match raw_host.split_once('@') {
            Some((pw, h)) if !pw.is_empty() => (Some(pw.to_string()), h.to_string()),
            Some((_, h)) => (None, h.to_string()),
            None => (None, raw_host),
        };
        let port = env::var("MPD_PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(6600);

        let endpoint = if host_part.starts_with('/') {
            MpdEndpoint::Unix(PathBuf::from(host_part))
        } else {
            MpdEndpoint::Tcp {
                host: if host_part.is_empty() {
                    "127.0.0.1".to_string()
                } else {
                    host_part
                },
                port,
            }
        };

        let music_dir = env::var("MPD_MUSIC_DIR")
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
            .map(|v| expand_tilde_and_home(&v))
            .or_else(|| read_mpd_conf_value("music_directory"))
            .unwrap_or_else(|| {
                let desktop_default = home_dir().join("Games_HDD1/MainMusicFolder/Music");
                if desktop_default.is_dir() {
                    desktop_default
                } else {
                    home_dir().join("Music")
                }
            });

        let playlist_dir = env::var("MPD_PLAYLIST_DIR")
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
            .map(|v| expand_tilde_and_home(&v))
            .or_else(|| read_mpd_conf_value("playlist_directory"))
            .unwrap_or_else(|| {
                let share = xdg_data_home().join("mpd/playlists");
                if share.is_dir() {
                    share
                } else {
                    xdg_config_home().join("mpd/playlists")
                }
            });

        MpdConfig {
            endpoint,
            mpd_auth,
            music_dir,
            playlist_dir,
        }
    })
}

enum MpdStream {
    Tcp(TcpStream),
    Unix(UnixStream),
}

impl MpdStream {
    fn try_clone(&self) -> std::io::Result<Self> {
        match self {
            Self::Tcp(s) => s.try_clone().map(Self::Tcp),
            Self::Unix(s) => s.try_clone().map(Self::Unix),
        }
    }

    fn set_timeouts(&self, timeout: Option<Duration>) -> std::io::Result<()> {
        match self {
            Self::Tcp(s) => {
                s.set_read_timeout(timeout)?;
                s.set_write_timeout(timeout)?;
            }
            Self::Unix(s) => {
                s.set_read_timeout(timeout)?;
                s.set_write_timeout(timeout)?;
            }
        }
        Ok(())
    }
}

impl Read for MpdStream {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Self::Tcp(s) => s.read(buf),
            Self::Unix(s) => s.read(buf),
        }
    }
}

impl Write for MpdStream {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        match self {
            Self::Tcp(s) => s.write(buf),
            Self::Unix(s) => s.write(buf),
        }
    }

    fn flush(&mut self) -> std::io::Result<()> {
        match self {
            Self::Tcp(s) => s.flush(),
            Self::Unix(s) => s.flush(),
        }
    }
}

struct MpdConn {
    reader: BufReader<MpdStream>,
    writer: MpdStream,
}

impl MpdConn {
    fn connect(read_timeout: Option<Duration>) -> std::io::Result<Self> {
        let cfg = resolve_mpd_config();
        let stream = match &cfg.endpoint {
            MpdEndpoint::Tcp { host, port } => {
                let addr: SocketAddr = (host.as_str(), *port)
                    .to_socket_addrs()?
                    .next()
                    .ok_or_else(|| {
                        std::io::Error::new(std::io::ErrorKind::AddrNotAvailable, "no MPD addr")
                    })?;
                MpdStream::Tcp(TcpStream::connect_timeout(&addr, MPD_TIMEOUT)?)
            }
            MpdEndpoint::Unix(path) => MpdStream::Unix(UnixStream::connect(path)?),
        };
        stream.set_timeouts(read_timeout)?;
        let writer = stream.try_clone()?;
        let mut conn = Self {
            reader: BufReader::new(stream),
            writer,
        };

        let mut banner = String::new();
        conn.reader.read_line(&mut banner)?;
        if !banner.starts_with("OK MPD") {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "invalid MPD banner",
            ));
        }

        if let Some(pw) = &cfg.mpd_auth {
            let (ok, _) = conn.command_lines(&[&format!("password {}", mpd_escape(pw))])?;
            if !ok {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::PermissionDenied,
                    "MPD auth rejected",
                ));
            }
        }
        Ok(conn)
    }

    fn send_commands(&mut self, cmds: &[&str]) -> std::io::Result<()> {
        if cmds.len() == 1 {
            self.writer.write_all(cmds[0].as_bytes())?;
            self.writer.write_all(b"\n")?;
        } else {
            self.writer.write_all(b"command_list_begin\n")?;
            for cmd in cmds {
                self.writer.write_all(cmd.as_bytes())?;
                self.writer.write_all(b"\n")?;
            }
            self.writer.write_all(b"command_list_end\n")?;
        }
        self.writer.flush()
    }

    fn read_response_lines(&mut self) -> std::io::Result<(bool, Vec<String>)> {
        let mut lines = Vec::new();
        let mut line = String::new();
        loop {
            line.clear();
            let n = self.reader.read_line(&mut line)?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "MPD closed connection",
                ));
            }
            let stripped = line.trim_end_matches(&['\r', '\n'][..]);
            if stripped == "OK" {
                return Ok((true, lines));
            }
            if stripped.starts_with("ACK ") {
                return Ok((false, lines));
            }
            lines.push(stripped.to_string());
        }
    }

    fn command_lines(&mut self, cmds: &[&str]) -> std::io::Result<(bool, Vec<String>)> {
        if cmds.is_empty() {
            return Ok((true, Vec::new()));
        }
        self.send_commands(cmds)?;
        self.read_response_lines()
    }

    fn command_map(&mut self, cmds: &[&str]) -> std::io::Result<(bool, HashMap<String, String>)> {
        let (ok, lines) = self.command_lines(cmds)?;
        let mut map = HashMap::new();
        for ln in lines {
            if let Some((k, v)) = ln.split_once(':') {
                let key = k.trim().to_string();
                map.entry(key).or_insert_with(|| v.trim_start().to_string());
            }
        }
        Ok((ok, map))
    }

    fn read_binary_command(&mut self, cmd: &str) -> std::io::Result<Option<(usize, Vec<u8>)>> {
        self.writer.write_all(cmd.as_bytes())?;
        self.writer.write_all(b"\n")?;
        self.writer.flush()?;

        let mut total_size: Option<usize> = None;
        let binary_len: Option<usize>;
        let mut line = String::new();
        loop {
            line.clear();
            let n = self.reader.read_line(&mut line)?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "MPD closed during binary read",
                ));
            }
            let stripped = line.trim_end_matches(&['\r', '\n'][..]);
            if stripped == "OK" || stripped.starts_with("ACK ") {
                return Ok(None);
            }
            if let Some((k, v)) = stripped.split_once(':') {
                match k.trim() {
                    "size" => total_size = v.trim().parse::<usize>().ok(),
                    "binary" => {
                        binary_len = v.trim().parse::<usize>().ok();
                        break;
                    }
                    _ => {}
                }
            }
        }

        let chunk_len = binary_len.unwrap_or(0);
        if chunk_len == 0 || chunk_len > MAX_ART_BYTES {
            return Ok(None);
        }

        let mut chunk = vec![0u8; chunk_len];
        self.reader.read_exact(&mut chunk)?;

        let mut nl = [0u8; 1];
        let _ = self.reader.read_exact(&mut nl);
        let (ok, _) = self.read_response_lines()?;
        if !ok {
            return Ok(None);
        }
        Ok(Some((total_size.unwrap_or(chunk_len), chunk)))
    }
}

pub fn mpd_escape(arg: &str) -> String {
    let escaped = arg.replace('\\', "\\\\").replace('"', "\\\"");
    format!("\"{escaped}\"")
}

fn read_m3u_items(playlist_name: &str) -> Option<Vec<String>> {
    let path = resolve_mpd_config()
        .playlist_dir
        .join(format!("{playlist_name}.m3u"));
    let text = fs::read_to_string(path).ok()?;
    let items = text
        .lines()
        .map(str::trim)
        .filter(|ln| !ln.is_empty() && !ln.starts_with('#'))
        .map(ToString::to_string)
        .collect();
    Some(items)
}

fn detect_active_mpd_playlist(
    conn: &mut MpdConn,
    queue_ver: Option<i64>,
    queue_len: Option<usize>,
) -> Option<String> {
    let (cached_pl, cached_ver) = read_active_playlist_state();
    if queue_ver.is_some() && cached_ver == queue_ver {
        return Some(cached_pl);
    }

    let mut detected = String::new();
    if let Some(q_len) = queue_len.filter(|&l| l > 0) {
        let mut candidates: Vec<(&'static str, HashSet<String>)> = Vec::new();
        for &(_, pl_name) in &SWITCHER_PLAYLISTS {
            if let Some(items) = read_m3u_items(pl_name)
                && items.len() == q_len
            {
                candidates.push((pl_name, items.into_iter().collect()));
            }
        }
        if !candidates.is_empty()
            && let Ok((true, q_lines)) = conn.command_lines(&["playlist"])
        {
            let q_uris: HashSet<String> = q_lines
                .into_iter()
                .filter_map(|ln| ln.split_once(":file:").map(|(_, u)| u.trim().to_string()))
                .collect();
            for (pl_name, item_set) in candidates {
                if q_uris == item_set {
                    detected = pl_name.to_string();
                    break;
                }
            }
        }
    }

    if queue_ver.is_some() {
        write_active_playlist_state(&detected, queue_ver);
    }
    Some(detected)
}

fn query_mpd_state(conn: &mut MpdConn) -> std::io::Result<Option<MediaState>> {
    let (ok, data) = conn.command_map(&["status", "currentsong"])?;
    if !ok || data.is_empty() {
        return Ok(None);
    }

    let status = match data.get("state").map(|s| s.to_ascii_lowercase()).as_deref() {
        Some("play") => PlaybackStatus::Playing,
        Some("pause") => PlaybackStatus::Paused,
        _ => return Ok(None),
    };

    let rel_file = data
        .get("file")
        .map(|s| s.trim().to_string())
        .unwrap_or_default();
    let raw_title = data
        .get("Title")
        .map(|s| s.trim().to_string())
        .unwrap_or_default();
    if rel_file.is_empty() && raw_title.is_empty() {
        return Ok(None);
    }

    let title = if !raw_title.is_empty() {
        raw_title
    } else {
        Path::new(&rel_file)
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("Unknown Track")
            .to_string()
    };

    let artist = data
        .get("Artist")
        .or_else(|| data.get("AlbumArtist"))
        .map(|s| s.trim().to_string())
        .unwrap_or_default();
    let album = data
        .get("Album")
        .map(|s| s.trim().to_string())
        .unwrap_or_default();

    let mut elapsed = data
        .get("elapsed")
        .and_then(|s| s.trim().parse::<f64>().ok());
    let mut duration = data
        .get("duration")
        .or_else(|| data.get("Time"))
        .and_then(|s| s.trim().parse::<f64>().ok());

    if (elapsed.is_none() || duration.is_none())
        && let Some(time_raw) = data.get("time")
        && let Some((t_el, t_dur)) = time_raw.split_once(':')
    {
        if elapsed.is_none() {
            elapsed = t_el.trim().parse::<f64>().ok();
        }
        if duration.is_none() {
            duration = t_dur.trim().parse::<f64>().ok();
        }
    }

    let volume = data
        .get("volume")
        .and_then(|s| s.trim().parse::<i32>().ok())
        .filter(|&v| (0..=100).contains(&v));

    let repeat_on = data.get("repeat").is_some_and(|s| s == "1");
    let single_on = data.get("single").is_some_and(|s| s == "1");
    let loop_mode = match (repeat_on, single_on) {
        (true, true) => LoopMode::Track,
        (true, false) => LoopMode::Playlist,
        _ => LoopMode::None,
    };

    let shuffle = data.get("random").is_some_and(|s| s == "1");
    let queue_ver = data
        .get("playlist")
        .and_then(|s| s.trim().parse::<i64>().ok());
    let queue_len = data
        .get("playlistlength")
        .and_then(|s| s.trim().parse::<usize>().ok());

    let active_playlist = detect_active_mpd_playlist(conn, queue_ver, queue_len);
    let art_url = if rel_file.is_empty() {
        String::new()
    } else {
        format!("mpd://{rel_file}")
    };

    Ok(Some(MediaState {
        backend: Backend::Mpd,
        player_instance: "mpd".to_string(),
        player_name: "mpd".to_string(),
        source_label: "MPD".to_string(),
        status,
        title,
        artist,
        album,
        file: rel_file,
        art_url,
        pos_sec: elapsed,
        duration_sec: duration,
        volume,
        loop_mode,
        loop_supported: true,
        shuffle,
        shuffle_supported: true,
        active_playlist,
        mpris_track_id: None,
        can_seek: duration.is_some_and(|d| (0.5..=86400.0 * 7.0).contains(&d)),
        fetched_at: Instant::now(),
    }))
}

pub fn fetch_mpd_state_once() -> Option<MediaState> {
    let mut conn = MpdConn::connect(Some(MPD_TIMEOUT)).ok()?;
    query_mpd_state(&mut conn).ok().flatten()
}

pub fn spawn_mpd_watcher(on_update: impl Fn(Option<MediaState>) + Send + 'static) {
    thread::Builder::new()
        .name("mpd-idle".to_string())
        .spawn(move || {
            let mut backoff_ms = 200u64;
            loop {
                match MpdConn::connect(Some(MPD_TIMEOUT)) {
                    Ok(mut conn) => {
                        backoff_ms = 200;
                        match query_mpd_state(&mut conn) {
                            Ok(st) => on_update(st),
                            Err(_) => {
                                on_update(None);
                                thread::sleep(Duration::from_millis(backoff_ms));
                                continue;
                            }
                        }

                        let _ = conn.reader.get_ref().set_timeouts(None);
                        loop {
                            if conn
                                .send_commands(&["idle player mixer options playlist stored_playlist"])
                                .is_err()
                            {
                                break;
                            }
                            let Ok((ok, _)) = conn.read_response_lines() else {
                                break;
                            };
                            if !ok {
                                break;
                            }
                            let _ = conn.reader.get_ref().set_timeouts(Some(MPD_TIMEOUT));
                            match query_mpd_state(&mut conn) {
                                Ok(st) => on_update(st),
                                Err(_) => break,
                            }
                            let _ = conn.reader.get_ref().set_timeouts(None);
                        }
                        on_update(None);
                    }
                    Err(_) => {
                        on_update(None);
                    }
                }
                thread::sleep(Duration::from_millis(backoff_ms));
                backoff_ms = (backoff_ms * 2).min(2000);
            }
        })
        .expect("failed to spawn mpd-idle thread");
}

pub fn perform_mpd_action(action: &str, value: Option<&str>, media: &MediaState) -> bool {
    let Ok(mut conn) = MpdConn::connect(Some(MPD_TIMEOUT)) else {
        return false;
    };

    match action {
        "play-pause" => {
            if media.status == PlaybackStatus::Playing {
                conn.command_map(&["pause 1"]).is_ok_and(|(ok, _)| ok)
            } else {
                conn.command_map(&["pause 0"]).is_ok_and(|(ok, _)| ok)
                    || conn.command_map(&["play"]).is_ok_and(|(ok, _)| ok)
            }
        }
        "next" => conn.command_map(&["next"]).is_ok_and(|(ok, _)| ok),
        "previous" => conn.command_map(&["previous"]).is_ok_and(|(ok, _)| ok),
        "shuffle" => {
            let target = match value {
                None => i32::from(!media.shuffle),
                Some(v) => i32::from(matches!(
                    v.to_ascii_lowercase().as_str(),
                    "1" | "on" | "true"
                )),
            };
            conn.command_map(&[&format!("random {target}")])
                .is_ok_and(|(ok, _)| ok)
        }
        "loop" => {
            let cmds: [&str; 2] = match value.unwrap_or("None") {
                "Playlist" => ["repeat 1", "single 0"],
                "Track" => ["repeat 1", "single 1"],
                _ => ["repeat 0", "single 0"],
            };
            conn.command_map(&cmds).is_ok_and(|(ok, _)| ok)
        }
        "seek" => {
            let sec = value
                .and_then(|v| v.parse::<f64>().ok())
                .unwrap_or(0.0)
                .max(0.0);
            conn.command_map(&[&format!("seekcur {sec:.2}")])
                .is_ok_and(|(ok, _)| ok)
        }
        "volume" => {
            let vol = value
                .and_then(|v| v.parse::<f64>().ok())
                .unwrap_or(0.0)
                .round()
                .clamp(0.0, 100.0) as i32;
            conn.command_map(&[&format!("setvol {vol}")])
                .is_ok_and(|(ok, _)| ok)
        }
        _ => false,
    }
}

/// Hardware knob / button MPD-only controls (exact parity with legacy mpd-control.sh).
pub fn perform_mpd_hw(cmd: &str, arg: Option<&str>) -> bool {
    match cmd {
        "vol" => {
            let Ok(delta) = arg.unwrap_or("0").parse::<i32>() else {
                return false;
            };
            let Ok(mut conn) = MpdConn::connect(Some(MPD_TIMEOUT)) else {
                return false;
            };
            let Ok((true, data)) = conn.command_map(&["status"]) else {
                return false;
            };
            let Some(cur) = data.get("volume").and_then(|v| v.trim().parse::<i32>().ok()) else {
                return false;
            };
            let nxt = (cur + delta).clamp(0, 100);
            conn.command_map(&[&format!("setvol {nxt}")])
                .is_ok_and(|(ok, _)| ok)
        }
        "toggle" => {
            let mut conn_opt = MpdConn::connect(Some(MPD_TIMEOUT)).ok();
            if conn_opt.is_none() {
                let _ = Command::new("systemctl")
                    .args(["--user", "start", "mpd.service"])
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status();
                for _ in 0..30 {
                    thread::sleep(Duration::from_millis(100));
                    if let Ok(c) = MpdConn::connect(Some(MPD_TIMEOUT)) {
                        conn_opt = Some(c);
                        break;
                    }
                }
            }
            let Some(mut conn) = conn_opt else {
                return false;
            };
            let Ok((true, data)) = conn.command_map(&["status"]) else {
                return false;
            };
            let qlen = data
                .get("playlistlength")
                .and_then(|v| v.trim().parse::<usize>().ok())
                .unwrap_or(0);
            if qlen == 0 {
                conn.command_lines(&["load \"MixOfAll\"", "random 1", "play"])
                    .is_ok_and(|(ok, _)| ok)
            } else if data.get("state").is_some_and(|s| s == "play") {
                conn.command_map(&["pause 1"]).is_ok_and(|(ok, _)| ok)
            } else {
                conn.command_map(&["pause 0"]).is_ok_and(|(ok, _)| ok)
                    || conn.command_map(&["play"]).is_ok_and(|(ok, _)| ok)
            }
        }
        "next" => MpdConn::connect(Some(MPD_TIMEOUT))
            .is_ok_and(|mut c| c.command_map(&["next"]).is_ok_and(|(ok, _)| ok)),
        "prev" => MpdConn::connect(Some(MPD_TIMEOUT))
            .is_ok_and(|mut c| c.command_map(&["previous"]).is_ok_and(|(ok, _)| ok)),
        _ => false,
    }
}

fn playlist_exists_nonempty(conn: &mut MpdConn, playlist_name: &str) -> bool {
    let Ok((true, lines)) = conn.command_lines(&["listplaylists"]) else {
        return false;
    };
    let found = lines.iter().any(|ln| {
        ln.strip_prefix("playlist:")
            .is_some_and(|rest| rest.trim() == playlist_name)
    });
    if !found {
        return false;
    }

    let cmd = format!("listplaylist {}", mpd_escape(playlist_name));
    let Ok((true, item_lines)) = conn.command_lines(&[&cmd]) else {
        return false;
    };
    item_lines.iter().any(|ln| {
        ln.strip_prefix("file:")
            .is_some_and(|rest| !rest.trim().is_empty())
    })
}

pub fn switch_mpd_playlist(playlist_name: &str) -> bool {
    if playlist_name.is_empty() {
        return false;
    }

    let Ok(lock_file) = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(SWITCH_LOCK_PATH)
    else {
        return false;
    };

    let flock_rc = unsafe { libc::flock(lock_file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
    if flock_rc != 0 {
        return false;
    }

    let result = (|| -> bool {
        let Ok(mut conn) = MpdConn::connect(Some(MPD_TIMEOUT)) else {
            return false;
        };
        if !playlist_exists_nonempty(&mut conn, playlist_name) {
            return false;
        }
        let load_cmd = format!("load {}", mpd_escape(playlist_name));
        let Ok((true, _)) = conn.command_lines(&["clear", &load_cmd, "random 0", "shuffle", "play 0"])
        else {
            return false;
        };
        let queue_ver = conn
            .command_map(&["status"])
            .ok()
            .filter(|(ok, _)| *ok)
            .and_then(|(_, st)| st.get("playlist").and_then(|v| v.parse::<i64>().ok()));
        write_active_playlist_state(playlist_name, queue_ver);
        true
    })();

    unsafe {
        libc::flock(lock_file.as_raw_fd(), libc::LOCK_UN);
    }
    result
}

fn fetch_mpd_binary_art(conn: &mut MpdConn, verb: &str, rel_file: &str) -> Option<Vec<u8>> {
    let escaped = mpd_escape(rel_file);
    let mut buf = Vec::new();
    let mut offset = 0usize;
    loop {
        let cmd = format!("{verb} {escaped} {offset}");
        let Some((total_size, chunk)) = conn.read_binary_command(&cmd).ok().flatten() else {
            break;
        };
        if chunk.is_empty() {
            break;
        }
        if buf.is_empty() && total_size <= MAX_ART_BYTES {
            buf.reserve(total_size);
        }
        if buf.len() + chunk.len() > MAX_ART_BYTES {
            return None;
        }
        buf.extend_from_slice(&chunk);
        offset = buf.len();
        if offset >= total_size {
            break;
        }
    }
    if buf.is_empty() { None } else { Some(buf) }
}

pub fn fetch_mpd_cover_bytes(rel_file: &str) -> Option<Vec<u8>> {
    if rel_file.is_empty() {
        return None;
    }
    if let Ok(mut conn) = MpdConn::connect(Some(Duration::from_millis(2000))) {
        if let Some(bytes) = fetch_mpd_binary_art(&mut conn, "readpicture", rel_file) {
            return Some(bytes);
        }
        if let Some(bytes) = fetch_mpd_binary_art(&mut conn, "albumart", rel_file) {
            return Some(bytes);
        }
    }

    if let Some(rel_parent) = Path::new(rel_file).parent() {
        let folder = resolve_mpd_config().music_dir.join(rel_parent);
        if folder.is_dir()
            && let Ok(entries) = fs::read_dir(&folder)
        {
            let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|x| x.path())).collect();
            paths.sort();
            for path in paths {
                if !path.is_file() {
                    continue;
                }
                let stem_ok = path
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .is_some_and(|s| COVER_STEMS.contains(&s.to_ascii_lowercase().as_str()));
                let ext_ok = path
                    .extension()
                    .and_then(|s| s.to_str())
                    .is_some_and(|s| COVER_EXTS.contains(&s.to_ascii_lowercase().as_str()));
                if stem_ok
                    && ext_ok
                    && let Ok(bytes) = fs::read(&path)
                    && !bytes.is_empty()
                    && bytes.len() <= MAX_ART_BYTES
                {
                    return Some(bytes);
                }
            }
        }
    }
    None
}
