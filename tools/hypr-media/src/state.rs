//! Shared media state, Waybar JSON formatting, and playlist persistence.

use serde::{Deserialize, Serialize};
use std::env;
use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::time::Instant;

pub const SWITCHER_PLAYLISTS: [(&str, &str); 3] = [
    ("Mix", "MixOfAll"),
    ("Headrape", "Headrape"),
    ("Calm", "Calm"),
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Backend {
    Mpd,
    Mpris,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PlaybackStatus {
    Playing,
    Paused,
}

impl PlaybackStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Playing => "Playing",
            Self::Paused => "Paused",
        }
    }

    pub fn upper_str(self) -> &'static str {
        match self {
            Self::Playing => "PLAYING",
            Self::Paused => "PAUSED",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum LoopMode {
    None,
    Playlist,
    Track,
}

impl LoopMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "None",
            Self::Playlist => "Playlist",
            Self::Track => "Track",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s {
            "Playlist" => Self::Playlist,
            "Track" => Self::Track,
            _ => Self::None,
        }
    }

    pub fn next_cycle(self) -> Self {
        match self {
            Self::None => Self::Playlist,
            Self::Playlist => Self::Track,
            Self::Track => Self::None,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct MediaState {
    pub backend: Backend,
    pub player_instance: String,
    pub player_name: String,
    pub source_label: String,
    pub status: PlaybackStatus,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub file: String,
    pub art_url: String,
    pub pos_sec: Option<f64>,
    pub duration_sec: Option<f64>,
    pub volume: Option<i32>,
    #[serde(rename = "loop")]
    pub loop_mode: LoopMode,
    pub loop_supported: bool,
    pub shuffle: bool,
    pub shuffle_supported: bool,
    pub active_playlist: Option<String>,
    #[serde(skip)]
    pub mpris_track_id: Option<String>,
    #[serde(skip)]
    pub can_seek: bool,
    #[serde(skip)]
    pub fetched_at: Instant,
}

impl MediaState {
    /// Return estimated playback position in seconds, advancing only while Playing.
    pub fn current_pos_sec(&self) -> Option<f64> {
        let base = self.pos_sec?;
        let pos = if self.status == PlaybackStatus::Playing {
            base + self.fetched_at.elapsed().as_secs_f64()
        } else {
            base
        };
        if let Some(dur) = self.duration_sec {
            if dur > 0.0 {
                return Some(pos.clamp(0.0, dur));
            }
        }
        Some(pos.max(0.0))
    }
}

pub fn home_dir() -> PathBuf {
    env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

pub fn xdg_config_home() -> PathBuf {
    env::var_os("XDG_CONFIG_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| home_dir().join(".config"))
}

pub fn xdg_data_home() -> PathBuf {
    env::var_os("XDG_DATA_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| home_dir().join(".local/share"))
}

pub fn runtime_dir() -> PathBuf {
    env::var_os("XDG_RUNTIME_DIR")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

pub fn expand_tilde_and_home(raw: &str) -> PathBuf {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("~/") {
        return home_dir().join(rest);
    }
    if trimmed == "~" {
        return home_dir();
    }
    let home_str = home_dir().to_string_lossy().into_owned();
    let replaced = trimmed
        .replace("$HOME", &home_str)
        .replace("${HOME}", &home_str);
    PathBuf::from(replaced)
}

pub fn active_playlist_state_file() -> PathBuf {
    runtime_dir().join("mpd-active-playlist.json")
}

#[derive(Debug, Serialize, Deserialize)]
struct ActivePlaylistState {
    playlist: String,
    queue_ver: Option<i64>,
}

pub fn read_active_playlist_state() -> (String, Option<i64>) {
    let path = active_playlist_state_file();
    let Ok(raw) = fs::read_to_string(path) else {
        return (String::new(), None);
    };
    match serde_json::from_str::<ActivePlaylistState>(&raw) {
        Ok(st) => (st.playlist, st.queue_ver),
        Err(_) => (String::new(), None),
    }
}

pub fn write_active_playlist_state(playlist_name: &str, queue_ver: Option<i64>) {
    let dest = active_playlist_state_file();
    let Some(parent) = dest.parent() else {
        return;
    };
    if fs::create_dir_all(parent).is_err() {
        return;
    }
    let payload = match serde_json::to_string(&ActivePlaylistState {
        playlist: playlist_name.to_string(),
        queue_ver,
    }) {
        Ok(s) => s,
        Err(_) => return,
    };

    let tmp_path = parent.join(format!(".mpd-active-pl.{}.tmp", std::process::id()));
    if let Ok(mut file) = fs::File::create(&tmp_path) {
        let _ = file.set_permissions(fs::Permissions::from_mode(0o600));
        if file.write_all(payload.as_bytes()).is_ok() && file.sync_all().is_ok() {
            let _ = fs::rename(&tmp_path, &dest);
            return;
        }
        let _ = fs::remove_file(&tmp_path);
    }
}

pub fn format_timestamp(seconds: Option<f64>) -> String {
    let Some(secs) = seconds else {
        return "--:--".to_string();
    };
    if !secs.is_finite() || secs < 0.0 {
        return "--:--".to_string();
    }
    let total = secs.round().max(0.0) as u64;
    let hours = total / 3600;
    let mins = (total % 3600) / 60;
    let s = total % 60;
    if hours > 0 {
        format!("{hours}:{mins:02}:{s:02}")
    } else {
        format!("{mins}:{s:02}")
    }
}

/// Strict 4-tier MPD-first selection matching `media_backend.py`.
pub fn select_active_media(mpd: Option<&MediaState>, mpris: &[MediaState]) -> Option<MediaState> {
    if let Some(m) = mpd {
        if m.status == PlaybackStatus::Playing {
            return Some(m.clone());
        }
    }
    if let Some(m) = mpris.iter().find(|p| p.status == PlaybackStatus::Playing) {
        return Some(m.clone());
    }
    if let Some(m) = mpd {
        if m.status == PlaybackStatus::Paused {
            return Some(m.clone());
        }
    }
    if let Some(m) = mpris.iter().find(|p| p.status == PlaybackStatus::Paused) {
        return Some(m.clone());
    }
    None
}

#[derive(Serialize)]
struct WaybarPayload<'a> {
    text: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    tooltip: Option<&'a str>,
    class: &'a str,
}

/// Format Waybar custom/media JSON payload identically to `media_backend.py`.
pub fn format_waybar_json(media: Option<&MediaState>, max_len_raw: usize) -> String {
    let max_len = if max_len_raw < 10 { 34 } else { max_len_raw };
    let Some(m) = media else {
        return serde_json::to_string(&WaybarPayload {
            text: "",
            tooltip: None,
            class: "stopped",
        })
        .unwrap_or_else(|_| r#"{"text":"","class":"stopped"}"#.to_string());
    };

    let full_meta = if m.artist.is_empty() {
        m.title.clone()
    } else if m.title.is_empty() {
        m.artist.clone()
    } else {
        format!("{} - {}", m.artist, m.title)
    };

    if full_meta.is_empty() {
        return serde_json::to_string(&WaybarPayload {
            text: "",
            tooltip: None,
            class: "stopped",
        })
        .unwrap_or_else(|_| r#"{"text":"","class":"stopped"}"#.to_string());
    }

    let meta = if full_meta.chars().count() > max_len {
        let mut s: String = full_meta.chars().take(max_len.saturating_sub(1)).collect();
        s.push('…');
        s
    } else {
        full_meta.clone()
    };

    let is_paused = m.status == PlaybackStatus::Paused;
    let icon = if is_paused { "󰏤" } else { "󰎈" };
    let cls = if is_paused { "paused" } else { "playing" };
    let text = format!("{icon} {meta}");
    let tooltip = format!("{} · {}: {}", m.source_label, m.status.as_str(), full_meta);

    serde_json::to_string(&WaybarPayload {
        text: &text,
        tooltip: Some(&tooltip),
        class: cls,
    })
    .unwrap_or_else(|_| r#"{"text":"","class":"stopped"}"#.to_string())
}
