//! Native session D-Bus MPRIS2 monitor & controller (zero playerctl subprocesses).

use crate::state::{Backend, LoopMode, MediaState, PlaybackStatus};
use gtk4::gio;
use gtk4::glib;
use gtk4::glib::variant::ObjectPath;
use gtk4::prelude::*;
use std::cell::RefCell;
use std::collections::HashMap;
use std::process::Command;
use std::rc::Rc;
use std::time::Instant;

const MPRIS_PREFIX: &str = "org.mpris.MediaPlayer2.";
const MPRIS_PATH: &str = "/org/mpris/MediaPlayer2";
const MPRIS_PLAYER_IFACE: &str = "org.mpris.MediaPlayer2.Player";
const DBUS_PROPS_IFACE: &str = "org.freedesktop.DBus.Properties";

fn is_mpd_mpris_name(name: &str) -> bool {
    let short = name.strip_prefix(MPRIS_PREFIX).unwrap_or(name);
    let lower = short.to_ascii_lowercase();
    lower.starts_with("mpd") || lower.starts_with("mpdris")
}

fn source_label_from_bus_name(bus_name: &str) -> String {
    let short = bus_name.strip_prefix(MPRIS_PREFIX).unwrap_or(bus_name);
    let base = short.split('.').next().unwrap_or(short);
    if base.is_empty() {
        "PLAYER".to_string()
    } else {
        base.to_ascii_uppercase()
    }
}

fn variant_to_f64(v: &glib::Variant) -> Option<f64> {
    v.get::<f64>()
        .or_else(|| v.get::<i64>().map(|x| x as f64))
        .or_else(|| v.get::<u64>().map(|x| x as f64))
        .or_else(|| v.get::<i32>().map(|x| x as f64))
        .or_else(|| v.get::<u32>().map(|x| x as f64))
}

fn parse_mpris_props(
    bus_name: &str,
    props: &HashMap<String, glib::Variant>,
) -> Option<MediaState> {
    let status_str = props
        .get("PlaybackStatus")
        .and_then(|v| v.get::<String>())
        .unwrap_or_default();
    let status = match status_str.as_str() {
        "Playing" => PlaybackStatus::Playing,
        "Paused" => PlaybackStatus::Paused,
        _ => return None,
    };

    let meta = props
        .get("Metadata")
        .and_then(|v| v.get::<HashMap<String, glib::Variant>>())
        .unwrap_or_default();

    let title = meta
        .get("xesam:title")
        .and_then(|v| v.get::<String>())
        .map(|s| s.trim().to_string())
        .unwrap_or_default();

    let artist = meta
        .get("xesam:artist")
        .and_then(|v| {
            v.get::<Vec<String>>()
                .map(|arr| {
                    arr.into_iter()
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty())
                        .collect::<Vec<_>>()
                        .join(", ")
                })
                .or_else(|| v.get::<String>().map(|s| s.trim().to_string()))
        })
        .unwrap_or_default();

    if title.is_empty() && artist.is_empty() {
        return None;
    }

    let album = meta
        .get("xesam:album")
        .and_then(|v| v.get::<String>())
        .map(|s| s.trim().to_string())
        .unwrap_or_default();

    let art_url = meta
        .get("mpris:artUrl")
        .and_then(|v| v.get::<String>())
        .map(|s| s.trim().to_string())
        .unwrap_or_default();

    let duration_sec = meta
        .get("mpris:length")
        .and_then(variant_to_f64)
        .filter(|&us| us > 0.0)
        .map(|us| us / 1_000_000.0);

    let pos_sec = props
        .get("Position")
        .and_then(variant_to_f64)
        .filter(|&us| us >= 0.0)
        .map(|us| us / 1_000_000.0);

    let mpris_track_id = meta
        .get("mpris:trackid")
        .and_then(|v| {
            v.get::<ObjectPath>()
                .map(|p| p.as_str().to_string())
                .or_else(|| v.get::<String>())
        })
        .filter(|s| !s.is_empty());

    let volume = props
        .get("Volume")
        .and_then(variant_to_f64)
        .filter(|v| (0.0..=1.5).contains(v))
        .map(|v| (v * 100.0).round().clamp(0.0, 100.0) as i32);

    let (loop_mode, loop_supported) = match props.get("LoopStatus").and_then(|v| v.get::<String>())
    {
        Some(ls) if matches!(ls.as_str(), "None" | "Playlist" | "Track") => {
            (LoopMode::from_str(&ls), true)
        }
        _ => (LoopMode::None, false),
    };

    let (shuffle, shuffle_supported) = match props.get("Shuffle").and_then(|v| v.get::<bool>()) {
        Some(b) => (b, true),
        None => (false, false),
    };

    let can_seek = props
        .get("CanSeek")
        .and_then(|v| v.get::<bool>())
        .unwrap_or(true);

    let short = bus_name.strip_prefix(MPRIS_PREFIX).unwrap_or(bus_name);
    let player_name = short.split('.').next().unwrap_or(short).to_string();

    Some(MediaState {
        backend: Backend::Mpris,
        player_instance: bus_name.to_string(),
        player_name,
        source_label: source_label_from_bus_name(bus_name),
        status,
        title: if title.is_empty() {
            "Unknown Track".to_string()
        } else {
            title
        },
        artist,
        album,
        file: String::new(),
        art_url,
        pos_sec,
        duration_sec,
        volume,
        loop_mode,
        loop_supported,
        shuffle,
        shuffle_supported,
        active_playlist: None,
        mpris_track_id,
        can_seek: can_seek && duration_sec.is_some_and(|d| (0.5..=86400.0 * 7.0).contains(&d)),
        fetched_at: Instant::now(),
    })
}

struct MprisInner {
    conn: Option<gio::DBusConnection>,
    _subs: Vec<gio::SignalSubscription>,
    players: HashMap<String, MediaState>,
    order: Vec<String>,
    owner_to_bus: HashMap<String, String>,
    bus_to_owner: HashMap<String, String>,
    on_change: Box<dyn Fn(Vec<MediaState>)>,
}

#[derive(Clone)]
pub struct MprisMonitor {
    inner: Rc<RefCell<MprisInner>>,
}

impl MprisMonitor {
    pub fn start(on_change: impl Fn(Vec<MediaState>) + 'static) -> Self {
        let conn = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok();
        let monitor = Self {
            inner: Rc::new(RefCell::new(MprisInner {
                conn: conn.clone(),
                _subs: Vec::new(),
                players: HashMap::new(),
                order: Vec::new(),
                owner_to_bus: HashMap::new(),
                bus_to_owner: HashMap::new(),
                on_change: Box::new(on_change),
            })),
        };

        let Some(conn) = conn else {
            return monitor;
        };

        // 1. Track MPRIS bus owners joining/leaving
        let m_owner = monitor.clone();
        let sub1 = conn.subscribe_to_signal(
            Some("org.freedesktop.DBus"),
            Some("org.freedesktop.DBus"),
            Some("NameOwnerChanged"),
            Some("/org/freedesktop/DBus"),
            None,
            gio::DBusSignalFlags::NONE,
            move |sig| {
                let Some((name, old_owner, new_owner)) =
                    sig.parameters.get::<(String, String, String)>()
                else {
                    return;
                };
                if !name.starts_with(MPRIS_PREFIX) || is_mpd_mpris_name(&name) {
                    return;
                }
                if new_owner.is_empty() {
                    m_owner.remove_player(&name, &old_owner);
                } else {
                    m_owner.set_owner(&name, &new_owner);
                    m_owner.refresh_player(&name);
                }
            },
        );

        // 2. React immediately to PropertiesChanged on any MPRIS player
        let m_props = monitor.clone();
        let sub2 = conn.subscribe_to_signal(
            None,
            Some(DBUS_PROPS_IFACE),
            Some("PropertiesChanged"),
            Some(MPRIS_PATH),
            Some(MPRIS_PLAYER_IFACE),
            gio::DBusSignalFlags::NONE,
            move |sig| {
                if !sig.sender_name.is_empty() {
                    m_props.refresh_by_sender(sig.sender_name);
                }
            },
        );

        // 3. React immediately to Seeked signals
        let m_seek = monitor.clone();
        let sub3 = conn.subscribe_to_signal(
            None,
            Some(MPRIS_PLAYER_IFACE),
            Some("Seeked"),
            Some(MPRIS_PATH),
            None,
            gio::DBusSignalFlags::NONE,
            move |sig| {
                if sig.sender_name.is_empty() {
                    return;
                }
                let Some((pos_us,)) = sig.parameters.get::<(i64,)>() else {
                    return;
                };
                m_seek.update_seeked_by_sender(sig.sender_name, pos_us);
            },
        );

        monitor.inner.borrow_mut()._subs = vec![sub1, sub2, sub3];

        // 4. Discover already-running MPRIS players
        let m_init = monitor.clone();
        conn.call(
            Some("org.freedesktop.DBus"),
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "ListNames",
            None,
            Some(glib::VariantTy::new("(as)").expect("valid type")),
            gio::DBusCallFlags::NONE,
            1500,
            gio::Cancellable::NONE,
            move |res| {
                let Ok(val) = res else { return };
                let Some((names,)) = val.get::<(Vec<String>,)>() else {
                    return;
                };
                for name in names {
                    if name.starts_with(MPRIS_PREFIX) && !is_mpd_mpris_name(&name) {
                        m_init.resolve_owner_and_refresh(&name);
                    }
                }
            },
        );

        monitor
    }

    fn emit_change(&self) {
        let inner = self.inner.borrow();
        let list: Vec<MediaState> = inner
            .order
            .iter()
            .filter_map(|k| inner.players.get(k).cloned())
            .collect();
        (inner.on_change)(list);
    }

    fn set_owner(&self, bus_name: &str, owner: &str) {
        let mut inner = self.inner.borrow_mut();
        if let Some(prev_owner) = inner.bus_to_owner.insert(bus_name.to_string(), owner.to_string())
        {
            inner.owner_to_bus.remove(&prev_owner);
        }
        inner
            .owner_to_bus
            .insert(owner.to_string(), bus_name.to_string());
    }

    fn remove_player(&self, bus_name: &str, old_owner: &str) {
        let changed = {
            let mut inner = self.inner.borrow_mut();
            inner.owner_to_bus.remove(old_owner);
            if let Some(prev) = inner.bus_to_owner.remove(bus_name) {
                inner.owner_to_bus.remove(&prev);
            }
            inner.order.retain(|n| n != bus_name);
            inner.players.remove(bus_name).is_some()
        };
        if changed {
            self.emit_change();
        }
    }

    fn resolve_owner_and_refresh(&self, bus_name: &str) {
        let Some(conn) = self.inner.borrow().conn.clone() else {
            return;
        };
        let mon = self.clone();
        let name = bus_name.to_string();
        let param = (bus_name,).to_variant();
        conn.call(
            Some("org.freedesktop.DBus"),
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "GetNameOwner",
            Some(&param),
            Some(glib::VariantTy::new("(s)").expect("valid type")),
            gio::DBusCallFlags::NONE,
            1200,
            gio::Cancellable::NONE,
            move |res| {
                if let Ok(val) = res
                    && let Some((owner,)) = val.get::<(String,)>()
                {
                    mon.set_owner(&name, &owner);
                }
                mon.refresh_player(&name);
            },
        );
    }

    fn refresh_by_sender(&self, sender: &str) {
        let bus_name = {
            let inner = self.inner.borrow();
            inner.owner_to_bus.get(sender).cloned()
        };
        if let Some(name) = bus_name {
            self.refresh_player(&name);
        } else if sender.starts_with(MPRIS_PREFIX) && !is_mpd_mpris_name(sender) {
            self.refresh_player(sender);
        }
    }

    fn update_seeked_by_sender(&self, sender: &str, pos_us: i64) {
        let updated = {
            let mut inner = self.inner.borrow_mut();
            let Some(bus_name) = inner.owner_to_bus.get(sender).cloned() else {
                return;
            };
            if let Some(player) = inner.players.get_mut(&bus_name) {
                player.pos_sec = Some((pos_us.max(0) as f64) / 1_000_000.0);
                player.fetched_at = Instant::now();
                true
            } else {
                false
            }
        };
        if updated {
            self.emit_change();
        }
    }

    pub fn refresh_all(&self) {
        let names: Vec<String> = self
            .inner
            .borrow()
            .bus_to_owner
            .keys()
            .cloned()
            .collect();
        for name in names {
            self.refresh_player(&name);
        }
    }

    fn refresh_player(&self, bus_name: &str) {
        let Some(conn) = self.inner.borrow().conn.clone() else {
            return;
        };
        let mon = self.clone();
        let name = bus_name.to_string();
        let param = (MPRIS_PLAYER_IFACE,).to_variant();
        conn.call(
            Some(bus_name),
            MPRIS_PATH,
            DBUS_PROPS_IFACE,
            "GetAll",
            Some(&param),
            Some(glib::VariantTy::new("(a{sv})").expect("valid type")),
            gio::DBusCallFlags::NONE,
            1200,
            gio::Cancellable::NONE,
            move |res| {
                let parsed = res
                    .ok()
                    .and_then(|v| v.get::<(HashMap<String, glib::Variant>,)>())
                    .and_then(|(props,)| parse_mpris_props(&name, &props));

                {
                    let mut inner = mon.inner.borrow_mut();
                    match parsed {
                        Some(state) => {
                            if !inner.order.iter().any(|n| n == &name) {
                                inner.order.push(name.clone());
                            }
                            inner.players.insert(name.clone(), state);
                        }
                        None => {
                            inner.order.retain(|n| n != &name);
                            inner.players.remove(&name);
                        }
                    }
                }
                mon.emit_change();
            },
        );
    }

    pub fn perform_action(&self, action: &str, value: Option<&str>, media: &MediaState) -> bool {
        let Some(conn) = self.inner.borrow().conn.clone() else {
            return false;
        };
        let bus = media.player_instance.clone();
        if bus.is_empty() {
            return false;
        }
        let mon = self.clone();

        match action {
            "play-pause" | "next" | "previous" => {
                let method = match action {
                    "play-pause" => "PlayPause",
                    "next" => "Next",
                    "previous" => "Previous",
                    _ => return false,
                };
                let bus_cb = bus.clone();
                conn.call(
                    Some(&bus),
                    MPRIS_PATH,
                    MPRIS_PLAYER_IFACE,
                    method,
                    None,
                    None,
                    gio::DBusCallFlags::NONE,
                    1200,
                    gio::Cancellable::NONE,
                    move |_| mon.refresh_player(&bus_cb),
                );
                true
            }
            "shuffle" => {
                let target = match value {
                    None => !media.shuffle,
                    Some(v) => matches!(v.to_ascii_lowercase().as_str(), "1" | "on" | "true"),
                };
                let params = (MPRIS_PLAYER_IFACE, "Shuffle", target.to_variant()).to_variant();
                let bus_cb = bus.clone();
                conn.call(
                    Some(&bus),
                    MPRIS_PATH,
                    DBUS_PROPS_IFACE,
                    "Set",
                    Some(&params),
                    None,
                    gio::DBusCallFlags::NONE,
                    1200,
                    gio::Cancellable::NONE,
                    move |_| mon.refresh_player(&bus_cb),
                );
                true
            }
            "loop" => {
                let mode = value.unwrap_or("None");
                let params = (MPRIS_PLAYER_IFACE, "LoopStatus", mode.to_variant()).to_variant();
                let bus_cb = bus.clone();
                conn.call(
                    Some(&bus),
                    MPRIS_PATH,
                    DBUS_PROPS_IFACE,
                    "Set",
                    Some(&params),
                    None,
                    gio::DBusCallFlags::NONE,
                    1200,
                    gio::Cancellable::NONE,
                    move |_| mon.refresh_player(&bus_cb),
                );
                true
            }
            "volume" => {
                let vol_f = (value
                    .and_then(|v| v.parse::<f64>().ok())
                    .unwrap_or(0.0)
                    / 100.0)
                    .clamp(0.0, 1.0);
                let params = (MPRIS_PLAYER_IFACE, "Volume", vol_f.to_variant()).to_variant();
                let bus_cb = bus.clone();
                conn.call(
                    Some(&bus),
                    MPRIS_PATH,
                    DBUS_PROPS_IFACE,
                    "Set",
                    Some(&params),
                    None,
                    gio::DBusCallFlags::NONE,
                    1200,
                    gio::Cancellable::NONE,
                    move |_| mon.refresh_player(&bus_cb),
                );
                true
            }
            "seek" => {
                let sec = value
                    .and_then(|v| v.parse::<f64>().ok())
                    .unwrap_or(0.0)
                    .max(0.0);
                let target_us = (sec * 1_000_000.0).round() as i64;
                if let Some(track_id) = &media.mpris_track_id
                    && let Ok(obj_path) = ObjectPath::try_from(track_id.as_str())
                {
                    let params = (obj_path, target_us).to_variant();
                    let bus_cb = bus.clone();
                    conn.call(
                        Some(&bus),
                        MPRIS_PATH,
                        MPRIS_PLAYER_IFACE,
                        "SetPosition",
                        Some(&params),
                        None,
                        gio::DBusCallFlags::NONE,
                        1200,
                        gio::Cancellable::NONE,
                        move |_| mon.refresh_player(&bus_cb),
                    );
                    return true;
                }
                if let Some(cur) = media.current_pos_sec() {
                    let delta_us = ((sec - cur) * 1_000_000.0).round() as i64;
                    let params = (delta_us,).to_variant();
                    let bus_cb = bus.clone();
                    conn.call(
                        Some(&bus),
                        MPRIS_PATH,
                        MPRIS_PLAYER_IFACE,
                        "Seek",
                        Some(&params),
                        None,
                        gio::DBusCallFlags::NONE,
                        1200,
                        gio::Cancellable::NONE,
                        move |_| mon.refresh_player(&bus_cb),
                    );
                    return true;
                }
                false
            }
            _ => false,
        }
    }
}

/// PipeWire fallback volume read (used only when MPD and MPRIS volume are unavailable).
pub fn read_wpctl_volume() -> (i32, bool) {
    let Ok(out) = Command::new("wpctl")
        .args(["get-volume", "@DEFAULT_AUDIO_SINK@"])
        .output()
    else {
        return (0, false);
    };
    if !out.status.success() {
        return (0, false);
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let muted = text.contains("[MUTED]");
    let pct = text
        .split_whitespace()
        .find_map(|tok| tok.parse::<f64>().ok())
        .map(|v| (v * 100.0).round().clamp(0.0, 100.0) as i32)
        .unwrap_or(0);
    (pct, muted)
}

/// PipeWire fallback volume write.
pub fn set_wpctl_volume(pct: i32) {
    let clamped = pct.clamp(0, 100);
    let _ = Command::new("wpctl")
        .args(["set-mute", "@DEFAULT_AUDIO_SINK@", "0"])
        .status();
    let _ = Command::new("wpctl")
        .args(["set-volume", "@DEFAULT_AUDIO_SINK@", &format!("{clamped}%")])
        .status();
}
