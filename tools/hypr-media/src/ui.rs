//! Resident GTK4 + gtk4-layer-shell media popover, event loop, Waybar broadcaster, and RAM art cache.

use crate::ipc::{self, DaemonRequest};
use crate::mpd;
use crate::mpris::{self, MprisMonitor};
use crate::state::{
    Backend, LoopMode, MediaState, PlaybackStatus, SWITCHER_PLAYLISTS, format_timestamp,
    format_waybar_json, select_active_media,
};
use crate::theme::ThemeManager;
use gdk_pixbuf::prelude::*;
use gtk4::gdk;
use gtk4::gio;
use gtk4::glib;
use gtk4::pango;
use gtk4::prelude::*;
use gtk4_layer_shell::{Edge, KeyboardMode, Layer, LayerShell};
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::fs;
use std::io::Write;
use std::os::unix::net::UnixStream;
use std::process::Command;
use std::rc::Rc;
use std::thread;
use std::time::{Duration, Instant};

const ART_SIZE: i32 = 82;
const ART_DECODE_MAX: i32 = 164;
const ART_CACHE_CAP: usize = 16;

enum InternalEvent {
    MpdUpdated(Option<MediaState>),
    ArtDecoded {
        token: u64,
        url: String,
        img: Option<DecodedArt>,
    },
    PlaylistSwitched,
    ActionCompleted,
    Shutdown,
}

struct DecodedArt {
    bytes: glib::Bytes,
    has_alpha: bool,
    bits_per_sample: i32,
    width: i32,
    height: i32,
    rowstride: i32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum VolumeSource {
    Mpd,
    MpdNa,
    Mpris,
    Wpctl,
}

struct WaybarSubscriber {
    stream: UnixStream,
    max_len: usize,
    last_sent: String,
}

struct AppState {
    _hold: gio::ApplicationHoldGuard,
    window: gtk4::ApplicationWindow,
    theme: ThemeManager,
    mpris: MprisMonitor,

    // Widgets
    art_stack: gtk4::Stack,
    art_picture: gtk4::Picture,
    status_lbl: gtk4::Label,
    title_lbl: gtk4::Label,
    artist_lbl: gtk4::Label,
    album_lbl: gtk4::Label,
    pos_lbl: gtk4::Label,
    dur_lbl: gtk4::Label,
    seek_adj: gtk4::Adjustment,
    seek_scale: gtk4::Scale,
    shuffle_btn: gtk4::Button,
    prev_btn: gtk4::Button,
    play_btn: gtk4::Button,
    next_btn: gtk4::Button,
    loop_btn: gtk4::Button,
    vol_icon: gtk4::Label,
    vol_scale: gtk4::Scale,
    vol_pct: gtk4::Label,
    playlist_box: gtk4::Box,
    playlist_buttons: HashMap<String, gtk4::Button>,

    // Media & UI state
    mpd_media: Option<MediaState>,
    mpris_players: Vec<MediaState>,
    active_media: Option<MediaState>,
    waybar_subs: Vec<WaybarSubscriber>,

    vol_source: VolumeSource,
    syncing_volume: Rc<Cell<bool>>,
    vol_debounce_src: Option<glib::SourceId>,
    ignore_vol_poll_until: Instant,

    duration_sec: f64,
    seekable: bool,
    syncing_seek: Rc<Cell<bool>>,
    seeking_drag: Rc<Cell<bool>>,
    seek_debounce_src: Option<glib::SourceId>,
    ignore_seek_poll_until: Instant,

    current_loop: LoopMode,
    loop_supported: bool,
    current_shuffle: bool,
    shuffle_supported: bool,
    switching_playlist: bool,

    current_art_url: String,
    art_token: u64,
    art_cache: VecDeque<(String, gdk::Texture)>,

    tick_src: Option<glib::SourceId>,
    internal_tx: async_channel::Sender<InternalEvent>,
}

fn find_gdk_monitor(name: &str, fx: i32, fy: i32) -> Option<gdk::Monitor> {
    let display = gdk::Display::default()?;
    let model = display.monitors();
    let n = model.n_items();
    let mut fallback_geo: Option<gdk::Monitor> = None;
    for i in 0..n {
        let Some(obj) = model.item(i) else {
            continue;
        };
        let Ok(mon) = obj.downcast::<gdk::Monitor>() else {
            continue;
        };
        if mon.connector().as_deref() == Some(name) {
            return Some(mon);
        }
        let geo = mon.geometry();
        if geo.x() == fx && geo.y() == fy {
            fallback_geo = Some(mon);
        }
    }
    fallback_geo
}

fn decode_image_bytes(raw: &[u8]) -> Option<DecodedArt> {
    if raw.is_empty() {
        return None;
    }
    let loader = gdk_pixbuf::PixbufLoader::new();
    loader.write(raw).ok()?;
    loader.close().ok()?;
    let mut pix = loader.pixbuf()?;

    let w = pix.width();
    let h = pix.height();
    let min_dim = w.min(h);
    if min_dim > ART_DECODE_MAX && w > 0 && h > 0 {
        let scale = ART_DECODE_MAX as f64 / min_dim as f64;
        let tw = ((w as f64 * scale).round() as i32).clamp(1, 512);
        let th = ((h as f64 * scale).round() as i32).clamp(1, 512);
        if let Some(scaled) = pix.scale_simple(tw, th, gdk_pixbuf::InterpType::Bilinear) {
            pix = scaled;
        }
    }

    let bytes = pix.read_pixel_bytes();
    Some(DecodedArt {
        bytes,
        has_alpha: pix.has_alpha(),
        bits_per_sample: pix.bits_per_sample(),
        width: pix.width(),
        height: pix.height(),
        rowstride: pix.rowstride(),
    })
}

fn decode_url_to_art(art_url: &str) -> Option<DecodedArt> {
    if let Some(rel_file) = art_url.strip_prefix("mpd://") {
        let raw = mpd::fetch_mpd_cover_bytes(rel_file)?;
        return decode_image_bytes(&raw);
    }
    if let Some(path_raw) = art_url.strip_prefix("file://") {
        let decoded = percent_decode(path_raw);
        let raw = fs::read(decoded).ok()?;
        return decode_image_bytes(&raw);
    }
    if art_url.starts_with("http://") || art_url.starts_with("https://") {
        let out = Command::new("curl")
            .args([
                "-fsSL",
                "--max-time",
                "6",
                "-A",
                "waybar-media-popover/1.0",
                art_url,
            ])
            .output()
            .ok()?;
        if out.status.success() {
            return decode_image_bytes(&out.stdout);
        }
    }
    None
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let h1 = (bytes[i + 1] as char).to_digit(16);
            let h2 = (bytes[i + 2] as char).to_digit(16);
            if let (Some(a), Some(b)) = (h1, h2) {
                out.push(((a << 4) | b) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

impl AppState {
    fn is_visible(&self) -> bool {
        self.window.is_visible()
    }

    fn hide_popover_rc(state_rc: &Rc<RefCell<Self>>) {
        let (window, was_visible) = {
            let mut st = state_rc.borrow_mut();
            st.seeking_drag.set(false);
            st.stop_ticker();
            (st.window.clone(), st.window.is_visible())
        };
        if was_visible {
            window.set_visible(false);
        }
    }

    fn show_popover_rc(state_rc: &Rc<RefCell<Self>>) {
        let window = {
            let mut st = state_rc.borrow_mut();
            if let Some((name, fx, fy)) = ipc::focused_hyprland_monitor()
                && let Some(mon) = find_gdk_monitor(&name, fx, fy)
            {
                st.window.set_monitor(Some(&mon));
            }

            // Refresh active backend position on open so elapsed timestamp is exact.
            if let Some(active) = &st.active_media {
                match active.backend {
                    Backend::Mpd => {
                        let tx = st.internal_tx.clone();
                        thread::spawn(move || {
                            let mpd_st = mpd::fetch_mpd_state_once();
                            let _ = tx.send_blocking(InternalEvent::MpdUpdated(mpd_st));
                        });
                    }
                    Backend::Mpris => {
                        st.mpris.refresh_all();
                    }
                }
            }

            st.sync_ui();
            st.window.clone()
        };
        window.present();
        Self::ensure_ticker_with_rc(state_rc);
    }

    fn toggle_popover_rc(state_rc: &Rc<RefCell<Self>>) {
        let visible = state_rc.borrow().is_visible();
        if visible {
            Self::hide_popover_rc(state_rc);
        } else {
            Self::show_popover_rc(state_rc);
        }
    }

    fn stop_ticker(&mut self) {
        if let Some(src) = self.tick_src.take() {
            src.remove();
        }
    }

    fn ensure_ticker_with_rc(state_rc: &Rc<RefCell<Self>>) {
        let should_run = {
            let st = state_rc.borrow();
            st.is_visible()
                && st
                    .active_media
                    .as_ref()
                    .is_some_and(|m| m.status == PlaybackStatus::Playing)
        };

        if !should_run {
            state_rc.borrow_mut().stop_ticker();
            return;
        }

        if state_rc.borrow().tick_src.is_some() {
            return;
        }

        let weak = Rc::downgrade(state_rc);
        let src = glib::timeout_add_local(Duration::from_millis(250), move || {
            let Some(rc) = weak.upgrade() else {
                return glib::ControlFlow::Break;
            };
            let mut st = rc.borrow_mut();
            if !st.is_visible()
                || st
                    .active_media
                    .as_ref()
                    .is_none_or(|m| m.status != PlaybackStatus::Playing)
            {
                st.tick_src = None;
                return glib::ControlFlow::Break;
            }
            st.tick_elapsed_only();
            glib::ControlFlow::Continue
        });
        state_rc.borrow_mut().tick_src = Some(src);
    }

    fn tick_elapsed_only(&mut self) {
        if !self.seekable
            || self.seeking_drag.get()
            || Instant::now() < self.ignore_seek_poll_until
        {
            return;
        }
        let Some(media) = &self.active_media else {
            return;
        };
        let Some(pos) = media.current_pos_sec() else {
            return;
        };
        let clamped = pos.clamp(0.0, self.duration_sec);
        let pos_txt = format_timestamp(Some(clamped));
        let dur_txt = format_timestamp(Some(self.duration_sec));
        self.syncing_seek.set(true);
        self.seek_scale.set_value(clamped);
        self.syncing_seek.set(false);
        self.pos_lbl.set_text(&pos_txt);
        self.seek_scale
            .set_tooltip_text(Some(&format!("{pos_txt} / {dur_txt}")));
    }

    fn recompute_active_media(&mut self) {
        self.active_media =
            select_active_media(self.mpd_media.as_ref(), &self.mpris_players);
        self.broadcast_waybar();
        if self.is_visible() {
            self.sync_ui();
        }
    }

    fn broadcast_waybar(&mut self) {
        let mut cache: HashMap<usize, String> = HashMap::new();
        let active_ref = self.active_media.as_ref();
        self.waybar_subs.retain_mut(|sub| {
            let json = cache
                .entry(sub.max_len)
                .or_insert_with(|| format_waybar_json(active_ref, sub.max_len));
            if *json == sub.last_sent {
                return true;
            }
            let mut msg = String::with_capacity(json.len() + 1);
            msg.push_str(json);
            msg.push('\n');
            match sub.stream.write_all(msg.as_bytes()) {
                Ok(()) => {
                    sub.last_sent = json.clone();
                    true
                }
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => true,
                Err(_) => false,
            }
        });
    }

    fn add_waybar_subscriber(&mut self, mut stream: UnixStream, max_len: usize) {
        let _ = stream.set_nonblocking(true);
        let json = format_waybar_json(self.active_media.as_ref(), max_len);
        let mut msg = String::with_capacity(json.len() + 1);
        msg.push_str(&json);
        msg.push('\n');
        if stream.write_all(msg.as_bytes()).is_ok() {
            self.waybar_subs.push(WaybarSubscriber {
                stream,
                max_len,
                last_sent: json,
            });
        }
    }

    fn sync_ui(&mut self) {
        let media = self.active_media.clone();

        self.status_lbl.remove_css_class("paused");
        self.status_lbl.remove_css_class("stopped");

        if let Some(m) = &media {
            self.status_lbl
                .set_text(&format!("{} · {}", m.source_label, m.status.upper_str()));
            match m.status {
                PlaybackStatus::Paused => {
                    self.status_lbl.add_css_class("paused");
                    self.play_btn.set_label("󰐊");
                }
                PlaybackStatus::Playing => {
                    self.play_btn.set_label("󰏤");
                }
            }

            self.title_lbl
                .set_text(if m.title.is_empty() { "Unknown Track" } else { &m.title });
            self.artist_lbl.set_text(if m.artist.is_empty() {
                "Unknown Artist"
            } else {
                &m.artist
            });
            self.album_lbl.set_text(&m.album);
            self.album_lbl.set_visible(!m.album.is_empty());

            self.prev_btn.set_sensitive(true);
            self.play_btn.set_sensitive(true);
            self.next_btn.set_sensitive(true);

            self.apply_shuffle_ui(m.shuffle, m.shuffle_supported);
            self.apply_loop_ui(m.loop_mode, m.loop_supported);
            self.update_seek_ui(true, m.current_pos_sec(), m.duration_sec, m.can_seek);
            self.load_art(&m.art_url);
        } else {
            self.status_lbl.add_css_class("stopped");
            self.status_lbl.set_text("NO ACTIVE MEDIA");
            self.title_lbl.set_text("Nothing Playing");
            self.artist_lbl
                .set_text("Start MPD (rmpc), Firefox, or Spotify");
            self.album_lbl.set_visible(false);
            self.play_btn.set_label("󰐊");

            self.prev_btn.set_sensitive(false);
            self.play_btn.set_sensitive(false);
            self.next_btn.set_sensitive(false);

            self.apply_shuffle_ui(false, false);
            self.apply_loop_ui(LoopMode::None, false);
            self.update_seek_ui(false, None, None, false);
            self.load_art("");
        }

        let (src, pct, muted) = self.read_volume(media.as_ref());
        self.vol_source = src;
        self.vol_scale.set_sensitive(src != VolumeSource::MpdNa);
        if Instant::now() >= self.ignore_vol_poll_until {
            self.syncing_volume.set(true);
            self.vol_scale.set_value(pct as f64);
            self.syncing_volume.set(false);
            self.update_vol_labels(pct, muted, src);
        }

        self.update_playlist_ui(media.as_ref());
    }

    fn read_volume(&self, media: Option<&MediaState>) -> (VolumeSource, i32, bool) {
        if let Some(m) = media {
            if m.backend == Backend::Mpd {
                return match m.volume {
                    Some(v) => (VolumeSource::Mpd, v, false),
                    None => (VolumeSource::MpdNa, 0, false),
                };
            }
            if let Some(v) = m.volume {
                return (VolumeSource::Mpris, v, false);
            }
        }
        let (pct, muted) = mpris::read_wpctl_volume();
        (VolumeSource::Wpctl, pct, muted)
    }

    fn update_vol_labels(&self, pct: i32, muted: bool, src: VolumeSource) {
        if muted || pct == 0 {
            self.vol_icon.set_text("󰝟");
            self.vol_icon.add_css_class("muted");
        } else {
            self.vol_icon.remove_css_class("muted");
            let glyph = if pct < 34 {
                "󰕿"
            } else if pct < 67 {
                "󰖀"
            } else {
                "󰕾"
            };
            self.vol_icon.set_text(glyph);
        }

        if src == VolumeSource::MpdNa {
            self.vol_pct.set_text("N/A");
            self.vol_icon
                .set_tooltip_text(Some("MPD Volume unavailable"));
            self.vol_scale
                .set_tooltip_text(Some("MPD Volume unavailable"));
            return;
        }

        if muted {
            self.vol_pct.set_text("Mute");
        } else {
            self.vol_pct.set_text(&format!("{pct}%"));
        }

        let tip = match src {
            VolumeSource::Mpd => "Player Volume (MPD)",
            VolumeSource::Mpris => "Player Volume (MPRIS)",
            VolumeSource::Wpctl => "System Volume (PipeWire)",
            VolumeSource::MpdNa => "MPD Volume unavailable",
        };
        self.vol_icon.set_tooltip_text(Some(tip));
        self.vol_scale
            .set_tooltip_text(Some(&format!("{tip}: {pct}%")));
    }

    fn apply_shuffle_ui(&mut self, enabled: bool, supported: bool) {
        self.shuffle_supported = supported;
        self.current_shuffle = enabled;
        self.shuffle_btn.remove_css_class("shuffle-active");
        self.shuffle_btn.set_sensitive(supported);
        self.shuffle_btn.set_label("󰒟");
        if !supported {
            self.shuffle_btn
                .set_tooltip_text(Some("Shuffle not supported by player"));
            return;
        }
        if enabled {
            self.shuffle_btn.add_css_class("shuffle-active");
            self.shuffle_btn
                .set_tooltip_text(Some("Shuffle: On (click to turn Off)"));
        } else {
            self.shuffle_btn
                .set_tooltip_text(Some("Shuffle: Off (click to turn On)"));
        }
    }

    fn apply_loop_ui(&mut self, mode: LoopMode, supported: bool) {
        self.loop_supported = supported;
        self.current_loop = mode;
        self.loop_btn.remove_css_class("loop-active");
        self.loop_btn.remove_css_class("loop-track");
        self.loop_btn.set_sensitive(supported);
        if !supported {
            self.loop_btn.set_label("󰑗");
            self.loop_btn
                .set_tooltip_text(Some("Repeat not supported by player"));
            return;
        }
        match mode {
            LoopMode::Playlist => {
                self.loop_btn.set_label("󰑖");
                self.loop_btn.add_css_class("loop-active");
                self.loop_btn
                    .set_tooltip_text(Some("Repeat: Playlist (click for Track)"));
            }
            LoopMode::Track => {
                self.loop_btn.set_label("󰑘");
                self.loop_btn.add_css_class("loop-track");
                self.loop_btn
                    .set_tooltip_text(Some("Repeat: Track (click for Off)"));
            }
            LoopMode::None => {
                self.loop_btn.set_label("󰑗");
                self.loop_btn
                    .set_tooltip_text(Some("Repeat: Off (click for Playlist)"));
            }
        }
    }

    fn update_seek_ui(
        &mut self,
        has_player: bool,
        pos_sec: Option<f64>,
        duration_sec: Option<f64>,
        can_seek: bool,
    ) {
        let seekable = has_player
            && can_seek
            && duration_sec.is_some_and(|d| (0.5..=86400.0 * 7.0).contains(&d));
        self.seekable = seekable;
        let dur = if seekable {
            duration_sec.unwrap_or(0.0)
        } else {
            0.0
        };
        self.duration_sec = dur;

        if !seekable {
            self.seeking_drag.set(false);
            self.pos_lbl.add_css_class("disabled");
            self.dur_lbl.add_css_class("disabled");
            self.seek_scale.set_sensitive(false);
            self.syncing_seek.set(true);
            self.seek_adj.set_upper(100.0);
            self.seek_scale.set_value(0.0);
            self.syncing_seek.set(false);
            if has_player && pos_sec.is_some_and(|p| p >= 0.0) {
                self.pos_lbl.set_text(&format_timestamp(pos_sec));
            } else {
                self.pos_lbl.set_text("--:--");
            }
            self.dur_lbl.set_text("--:--");
            self.seek_scale
                .set_tooltip_text(Some("Seeking unavailable"));
            return;
        }

        self.pos_lbl.remove_css_class("disabled");
        self.dur_lbl.remove_css_class("disabled");
        self.seek_scale.set_sensitive(true);
        let dur_txt = format_timestamp(Some(dur));
        self.dur_lbl.set_text(&dur_txt);

        if self.seeking_drag.get() || Instant::now() < self.ignore_seek_poll_until {
            return;
        }

        let clamped_pos = pos_sec.unwrap_or(0.0).clamp(0.0, dur);
        let pos_txt = format_timestamp(Some(clamped_pos));
        self.syncing_seek.set(true);
        self.seek_adj.set_upper(dur.max(1.0));
        self.seek_scale.set_value(clamped_pos);
        self.syncing_seek.set(false);
        self.pos_lbl.set_text(&pos_txt);
        self.seek_scale
            .set_tooltip_text(Some(&format!("{pos_txt} / {dur_txt}")));
    }

    fn update_playlist_ui(&self, media: Option<&MediaState>) {
        let is_mpd = media.is_some_and(|m| m.backend == Backend::Mpd);
        if !is_mpd {
            if self.playlist_box.is_visible() {
                self.playlist_box.set_visible(false);
            }
            for btn in self.playlist_buttons.values() {
                btn.remove_css_class("playlist-active");
            }
            return;
        }

        if !self.playlist_box.is_visible() {
            self.playlist_box.set_visible(true);
        }

        let active_pl = media
            .and_then(|m| m.active_playlist.as_deref())
            .unwrap_or("");
        for (pl_name, btn) in &self.playlist_buttons {
            if pl_name == active_pl {
                btn.add_css_class("playlist-active");
            } else {
                btn.remove_css_class("playlist-active");
            }
        }
    }

    fn load_art(&mut self, art_url: &str) {
        if art_url == self.current_art_url {
            return;
        }
        self.current_art_url = art_url.to_string();
        self.art_token += 1;
        let token = self.art_token;

        if art_url.is_empty() {
            self.art_picture.set_paintable(Option::<&gdk::Texture>::None);
            self.art_stack.set_visible_child_name("fallback");
            return;
        }

        if let Some(pos) = self.art_cache.iter().position(|(u, _)| u == art_url) {
            let tex = self.art_cache[pos].1.clone();
            if pos + 1 < self.art_cache.len() {
                let entry = self.art_cache.remove(pos).unwrap();
                self.art_cache.push_back(entry);
            }
            self.art_picture.set_paintable(Some(&tex));
            self.art_stack.set_visible_child_name("image");
            return;
        }

        let url_owned = art_url.to_string();
        let tx = self.internal_tx.clone();
        thread::spawn(move || {
            let img = decode_url_to_art(&url_owned);
            let _ = tx.send_blocking(InternalEvent::ArtDecoded {
                token,
                url: url_owned,
                img,
            });
        });
    }

    fn on_art_decoded(&mut self, token: u64, url: String, img: Option<DecodedArt>) {
        let Some(decoded) = img else {
            if token == self.art_token {
                self.art_picture.set_paintable(Option::<&gdk::Texture>::None);
                self.art_stack.set_visible_child_name("fallback");
            }
            return;
        };

        let pix = gdk_pixbuf::Pixbuf::from_bytes(
            &decoded.bytes,
            gdk_pixbuf::Colorspace::Rgb,
            decoded.has_alpha,
            decoded.bits_per_sample,
            decoded.width,
            decoded.height,
            decoded.rowstride,
        );
        let tex = gdk::Texture::for_pixbuf(&pix);

        if self.art_cache.len() >= ART_CACHE_CAP {
            self.art_cache.pop_front();
        }
        self.art_cache.retain(|(u, _)| u != &url);
        self.art_cache.push_back((url, tex.clone()));

        if token == self.art_token {
            self.art_picture.set_paintable(Some(&tex));
            self.art_stack.set_visible_child_name("image");
        }
    }

    fn perform_action(&mut self, action: &str, value: Option<&str>) -> bool {
        if action == "switch-playlist" {
            let pl = value.unwrap_or("").to_string();
            return self.trigger_playlist_switch(pl);
        }

        let Some(media) = self.active_media.clone() else {
            return false;
        };

        match media.backend {
            Backend::Mpd => {
                let act = action.to_string();
                let val = value.map(ToString::to_string);
                let tx = self.internal_tx.clone();
                thread::spawn(move || {
                    let ok = mpd::perform_mpd_action(&act, val.as_deref(), &media);
                    if ok {
                        let _ = tx.send_blocking(InternalEvent::ActionCompleted);
                    }
                });
                true
            }
            Backend::Mpris => self.mpris.perform_action(action, value, &media),
        }
    }

    fn trigger_playlist_switch(&mut self, playlist_name: String) -> bool {
        if self.switching_playlist || playlist_name.is_empty() {
            return false;
        }
        self.switching_playlist = true;
        let tx = self.internal_tx.clone();
        thread::spawn(move || {
            let _ = mpd::switch_mpd_playlist(&playlist_name);
            let _ = tx.send_blocking(InternalEvent::PlaylistSwitched);
        });
        true
    }
}

pub fn run_daemon() -> i32 {
    if std::env::var_os("GSK_RENDERER").is_none() {
        unsafe {
            std::env::set_var("GSK_RENDERER", "cairo");
        }
    }
    if std::env::var_os("GDK_DISABLE").is_none() {
        unsafe {
            std::env::set_var("GDK_DISABLE", "vulkan,gl");
        }
    }
    let sig_tx_ready = install_signal_mask();

    let app = gtk4::Application::builder()
        .application_id("org.hypr.media")
        .flags(gio::ApplicationFlags::NON_UNIQUE)
        .build();

    let exit_code = Rc::new(RefCell::new(0i32));
    let exit_ref = exit_code.clone();

    app.connect_activate(move |app| {
        let hold = app.hold();
        let theme = ThemeManager::new();

        let window = gtk4::ApplicationWindow::builder()
            .application(app)
            .title("Media Player")
            .decorated(false)
            .build();
        window.set_widget_name("media-popover-window");

        window.init_layer_shell();
        window.set_namespace(Some("media-popover"));
        window.set_layer(Layer::Top);
        window.set_exclusive_zone(0);
        window.set_keyboard_mode(KeyboardMode::OnDemand);
        for edge in [Edge::Top, Edge::Bottom, Edge::Left, Edge::Right] {
            window.set_anchor(edge, true);
        }

        if !gtk4_layer_shell::is_supported() {
            eprintln!("[hypr-media] warning: gtk4-layer-shell reports unsupported on display");
        }

        // Layout hierarchy
        let backdrop = gtk4::Box::new(gtk4::Orientation::Vertical, 0);
        backdrop.set_widget_name("backdrop");
        backdrop.set_hexpand(true);
        backdrop.set_vexpand(true);
        window.set_child(Some(&backdrop));

        let card = gtk4::Box::new(gtk4::Orientation::Vertical, 12);
        card.set_widget_name("popover-card");
        card.set_halign(gtk4::Align::Center);
        card.set_valign(gtk4::Align::Start);
        card.set_margin_top(6);
        card.set_width_request(368);
        backdrop.append(&card);

        // Top row: rounded album art + metadata
        let top_row = gtk4::Box::new(gtk4::Orientation::Horizontal, 12);
        card.append(&top_row);

        let art_frame = gtk4::Box::new(gtk4::Orientation::Vertical, 0);
        art_frame.set_widget_name("art-frame");
        art_frame.set_size_request(ART_SIZE, ART_SIZE);
        art_frame.set_overflow(gtk4::Overflow::Hidden);
        top_row.append(&art_frame);

        let art_stack = gtk4::Stack::new();
        art_stack.set_size_request(ART_SIZE, ART_SIZE);
        art_frame.append(&art_stack);

        let fallback_lbl = gtk4::Label::new(Some("󰎈"));
        fallback_lbl.set_widget_name("art-fallback-icon");
        fallback_lbl.set_halign(gtk4::Align::Center);
        fallback_lbl.set_valign(gtk4::Align::Center);
        art_stack.add_named(&fallback_lbl, Some("fallback"));

        let art_picture = gtk4::Picture::new();
        art_picture.set_size_request(ART_SIZE, ART_SIZE);
        art_picture.set_content_fit(gtk4::ContentFit::Cover);
        art_picture.set_can_shrink(true);
        art_stack.add_named(&art_picture, Some("image"));
        art_stack.set_visible_child_name("fallback");

        let meta_box = gtk4::Box::new(gtk4::Orientation::Vertical, 3);
        meta_box.set_valign(gtk4::Align::Center);
        meta_box.set_hexpand(true);
        top_row.append(&meta_box);

        let status_lbl = gtk4::Label::new(Some("NO ACTIVE MEDIA"));
        status_lbl.set_widget_name("status-label");
        status_lbl.set_xalign(0.0);
        status_lbl.set_ellipsize(pango::EllipsizeMode::End);
        status_lbl.set_max_width_chars(28);
        meta_box.append(&status_lbl);

        let title_lbl = gtk4::Label::new(Some("Nothing Playing"));
        title_lbl.set_widget_name("track-title");
        title_lbl.set_xalign(0.0);
        title_lbl.set_ellipsize(pango::EllipsizeMode::End);
        title_lbl.set_max_width_chars(23);
        meta_box.append(&title_lbl);

        let artist_lbl = gtk4::Label::new(Some("Start MPD (rmpc), Firefox, or Spotify"));
        artist_lbl.set_widget_name("track-artist");
        artist_lbl.set_xalign(0.0);
        artist_lbl.set_ellipsize(pango::EllipsizeMode::End);
        artist_lbl.set_max_width_chars(27);
        meta_box.append(&artist_lbl);

        let album_lbl = gtk4::Label::new(Some(""));
        album_lbl.set_widget_name("track-album");
        album_lbl.set_xalign(0.0);
        album_lbl.set_ellipsize(pango::EllipsizeMode::End);
        album_lbl.set_max_width_chars(29);
        album_lbl.set_visible(false);
        meta_box.append(&album_lbl);

        let divider = gtk4::Box::new(gtk4::Orientation::Horizontal, 0);
        divider.set_widget_name("divider");
        card.append(&divider);

        // Seek row
        let seek_row = gtk4::Box::new(gtk4::Orientation::Horizontal, 8);
        card.append(&seek_row);

        let pos_lbl = gtk4::Label::new(Some("--:--"));
        pos_lbl.set_widget_name("seek-pos");
        pos_lbl.set_xalign(0.0);
        seek_row.append(&pos_lbl);

        let seek_adj = gtk4::Adjustment::new(0.0, 0.0, 100.0, 1.0, 5.0, 0.0);
        let seek_scale = gtk4::Scale::new(gtk4::Orientation::Horizontal, Some(&seek_adj));
        seek_scale.set_widget_name("seek-scale");
        seek_scale.set_draw_value(false);
        seek_scale.set_hexpand(true);
        seek_scale.set_sensitive(false);
        seek_row.append(&seek_scale);

        let dur_lbl = gtk4::Label::new(Some("--:--"));
        dur_lbl.set_widget_name("seek-dur");
        dur_lbl.set_xalign(1.0);
        seek_row.append(&dur_lbl);

        // Controls row
        let ctrl_row = gtk4::Box::new(gtk4::Orientation::Horizontal, 8);
        ctrl_row.set_halign(gtk4::Align::Center);
        card.append(&ctrl_row);

        let shuffle_btn = gtk4::Button::with_label("󰒟");
        shuffle_btn.add_css_class("media-btn");
        shuffle_btn.add_css_class("shuffle-btn");
        shuffle_btn.set_tooltip_text(Some("Shuffle: Off"));
        ctrl_row.append(&shuffle_btn);

        let prev_btn = gtk4::Button::with_label("󰒮");
        prev_btn.add_css_class("media-btn");
        prev_btn.set_tooltip_text(Some("Previous Track"));
        ctrl_row.append(&prev_btn);

        let play_btn = gtk4::Button::with_label("󰐊");
        play_btn.add_css_class("play-btn");
        play_btn.set_tooltip_text(Some("Play / Pause"));
        ctrl_row.append(&play_btn);

        let next_btn = gtk4::Button::with_label("󰒭");
        next_btn.add_css_class("media-btn");
        next_btn.set_tooltip_text(Some("Next Track"));
        ctrl_row.append(&next_btn);

        let loop_btn = gtk4::Button::with_label("󰑗");
        loop_btn.add_css_class("media-btn");
        loop_btn.add_css_class("loop-btn");
        loop_btn.set_tooltip_text(Some("Repeat: Off"));
        ctrl_row.append(&loop_btn);

        // Volume row
        let vol_row = gtk4::Box::new(gtk4::Orientation::Horizontal, 8);
        card.append(&vol_row);

        let vol_icon = gtk4::Label::new(Some("󰕾"));
        vol_icon.set_widget_name("vol-icon");
        vol_row.append(&vol_icon);

        let vol_adj = gtk4::Adjustment::new(50.0, 0.0, 100.0, 2.0, 10.0, 0.0);
        let vol_scale = gtk4::Scale::new(gtk4::Orientation::Horizontal, Some(&vol_adj));
        vol_scale.set_widget_name("vol-scale");
        vol_scale.set_draw_value(false);
        vol_scale.set_hexpand(true);
        vol_row.append(&vol_scale);

        let vol_pct = gtk4::Label::new(Some("50%"));
        vol_pct.set_widget_name("vol-pct");
        vol_pct.set_xalign(1.0);
        vol_row.append(&vol_pct);

        // MPD-only playlist switcher row
        let playlist_box = gtk4::Box::new(gtk4::Orientation::Horizontal, 6);
        playlist_box.set_widget_name("playlist-switcher");
        playlist_box.set_homogeneous(true);
        playlist_box.set_visible(false);
        card.append(&playlist_box);

        let mut playlist_buttons = HashMap::new();
        for &(label, pl_name) in &SWITCHER_PLAYLISTS {
            let btn = gtk4::Button::with_label(label);
            btn.add_css_class("playlist-btn");
            btn.set_tooltip_text(Some(&format!("Shuffle & play {pl_name}")));
            playlist_box.append(&btn);
            playlist_buttons.insert(pl_name.to_string(), btn);
        }

        let (internal_tx, internal_rx) = async_channel::unbounded::<InternalEvent>();
        let (ipc_tx, ipc_rx) = async_channel::unbounded::<DaemonRequest>();

        if let Err(err) = ipc::start_ipc_server(ipc_tx) {
            eprintln!("[hypr-media] {err}");
            *exit_ref.borrow_mut() = 1;
            app.quit();
            return;
        }

        // Placeholder MprisMonitor before wiring AppState callback
        let state_cell: Rc<RefCell<Option<Rc<RefCell<AppState>>>>> = Rc::new(RefCell::new(None));
        let state_for_mpris = state_cell.clone();
        let mpris = MprisMonitor::start(move |players| {
            if let Some(rc) = state_for_mpris.borrow().as_ref() {
                let mut st = rc.borrow_mut();
                st.mpris_players = players;
                st.recompute_active_media();
                drop(st);
                AppState::ensure_ticker_with_rc(rc);
            }
        });

        let syncing_volume = Rc::new(Cell::new(false));
        let syncing_seek = Rc::new(Cell::new(false));
        let seeking_drag = Rc::new(Cell::new(false));

        let state_rc = Rc::new(RefCell::new(AppState {
            _hold: hold,
            window: window.clone(),
            theme,
            mpris,
            art_stack,
            art_picture,
            status_lbl,
            title_lbl,
            artist_lbl,
            album_lbl,
            pos_lbl,
            dur_lbl,
            seek_adj,
            seek_scale: seek_scale.clone(),
            shuffle_btn: shuffle_btn.clone(),
            prev_btn: prev_btn.clone(),
            play_btn: play_btn.clone(),
            next_btn: next_btn.clone(),
            loop_btn: loop_btn.clone(),
            vol_icon,
            vol_scale: vol_scale.clone(),
            vol_pct,
            playlist_box,
            playlist_buttons: playlist_buttons.clone(),
            mpd_media: None,
            mpris_players: Vec::new(),
            active_media: None,
            waybar_subs: Vec::new(),
            vol_source: VolumeSource::Wpctl,
            syncing_volume: syncing_volume.clone(),
            vol_debounce_src: None,
            ignore_vol_poll_until: Instant::now(),
            duration_sec: 0.0,
            seekable: false,
            syncing_seek: syncing_seek.clone(),
            seeking_drag: seeking_drag.clone(),
            seek_debounce_src: None,
            ignore_seek_poll_until: Instant::now(),
            current_loop: LoopMode::None,
            loop_supported: false,
            current_shuffle: false,
            shuffle_supported: false,
            switching_playlist: false,
            current_art_url: String::new(),
            art_token: 0,
            art_cache: VecDeque::with_capacity(ART_CACHE_CAP),
            tick_src: None,
            internal_tx: internal_tx.clone(),
        }));
        *state_cell.borrow_mut() = Some(state_rc.clone());

        // Start zero-polling MPD idle watcher
        let mpd_tx = internal_tx.clone();
        mpd::spawn_mpd_watcher(move |media| {
            let _ = mpd_tx.send_blocking(InternalEvent::MpdUpdated(media));
        });

        // Click outside card dismisses popover
        let backdrop_click = gtk4::GestureClick::new();
        backdrop_click.set_button(0);
        let rc_backdrop = state_rc.clone();
        let backdrop_ref = backdrop.clone();
        let card_ref = card.clone();
        backdrop_click.connect_pressed(move |_g, _n, x, y| {
            let inside = backdrop_ref
                .compute_bounds(&card_ref)
                .is_some_and(|rect| {
                    rect.contains_point(&gtk4::graphene::Point::new(x as f32, y as f32))
                });
            if !inside {
                AppState::hide_popover_rc(&rc_backdrop);
            }
        });
        backdrop.add_controller(backdrop_click);

        // Escape key dismisses popover
        let key_ctrl = gtk4::EventControllerKey::new();
        key_ctrl.set_propagation_phase(gtk4::PropagationPhase::Capture);
        let rc_key = state_rc.clone();
        key_ctrl.connect_key_pressed(move |_ctrl, key, _code, _mods| {
            if key == gdk::Key::Escape {
                AppState::hide_popover_rc(&rc_key);
                return glib::Propagation::Stop;
            }
            glib::Propagation::Proceed
        });
        window.add_controller(key_ctrl);

        // Transport button signals
        let rc = state_rc.clone();
        prev_btn.connect_clicked(move |_| {
            rc.borrow_mut().perform_action("previous", None);
        });

        let rc = state_rc.clone();
        play_btn.connect_clicked(move |_| {
            rc.borrow_mut().perform_action("play-pause", None);
        });

        let rc = state_rc.clone();
        next_btn.connect_clicked(move |_| {
            rc.borrow_mut().perform_action("next", None);
        });

        let rc = state_rc.clone();
        shuffle_btn.connect_clicked(move |_| {
            let mut st = rc.borrow_mut();
            if !st.shuffle_supported {
                return;
            }
            let nxt = !st.current_shuffle;
            let arg = if nxt { "1" } else { "0" };
            if st.perform_action("shuffle", Some(arg)) {
                st.apply_shuffle_ui(nxt, true);
            }
        });

        let rc = state_rc.clone();
        loop_btn.connect_clicked(move |_| {
            let mut st = rc.borrow_mut();
            if !st.loop_supported {
                return;
            }
            let nxt = st.current_loop.next_cycle();
            if st.perform_action("loop", Some(nxt.as_str())) {
                st.apply_loop_ui(nxt, true);
            }
        });

        // Playlist switcher buttons
        for (pl_name, btn) in playlist_buttons {
            let rc = state_rc.clone();
            btn.connect_clicked(move |_| {
                rc.borrow_mut().trigger_playlist_switch(pl_name.clone());
            });
        }

        // Seek bar drag-lock + smooth 144Hz scrubbing
        let seek_gesture = gtk4::GestureClick::new();
        seek_gesture.set_propagation_phase(gtk4::PropagationPhase::Capture);
        seek_gesture.set_button(1);

        let rc = state_rc.clone();
        let seeking_drag_press = seeking_drag.clone();
        seek_gesture.connect_pressed(move |_g, _n, _x, _y| {
            let mut st = rc.borrow_mut();
            if !st.seekable {
                return;
            }
            seeking_drag_press.set(true);
            if let Some(src) = st.seek_debounce_src.take() {
                src.remove();
            }
        });

        let rc = state_rc.clone();
        let seeking_drag_rel = seeking_drag.clone();
        seek_gesture.connect_released(move |_g, _n, _x, _y| {
            let mut st = rc.borrow_mut();
            if !st.seekable {
                seeking_drag_rel.set(false);
                return;
            }
            seeking_drag_rel.set(false);
            if let Some(src) = st.seek_debounce_src.take() {
                src.remove();
            }
            st.ignore_seek_poll_until = Instant::now() + Duration::from_millis(600);
            let target = st.seek_scale.value().clamp(0.0, st.duration_sec);
            st.perform_action("seek", Some(&format!("{target:.2}")));
        });

        let seeking_drag_cancel = seeking_drag.clone();
        seek_gesture.connect_cancel(move |_g, _seq| {
            seeking_drag_cancel.set(false);
        });
        seek_scale.add_controller(seek_gesture);

        let rc = state_rc.clone();
        let syncing_seek_cb = syncing_seek.clone();
        let seeking_drag_vc = seeking_drag.clone();
        seek_scale.connect_value_changed(move |scale| {
            if syncing_seek_cb.get() {
                return;
            }
            let mut st = rc.borrow_mut();
            if !st.seekable || st.duration_sec <= 0.0 {
                return;
            }
            let val = scale.value().clamp(0.0, st.duration_sec);
            let pos_txt = format_timestamp(Some(val));
            let dur_txt = format_timestamp(Some(st.duration_sec));
            st.pos_lbl.set_text(&pos_txt);
            scale.set_tooltip_text(Some(&format!("{pos_txt} / {dur_txt}")));
            st.ignore_seek_poll_until = Instant::now() + Duration::from_millis(600);
            if !seeking_drag_vc.get() {
                if let Some(src) = st.seek_debounce_src.take() {
                    src.remove();
                }
                let rc_inner = rc.clone();
                let src = glib::timeout_add_local_once(Duration::from_millis(60), move || {
                    let mut st_in = rc_inner.borrow_mut();
                    st_in.seek_debounce_src = None;
                    if st_in.seekable && st_in.duration_sec > 0.0 {
                        let clamped = val.clamp(0.0, st_in.duration_sec);
                        st_in.ignore_seek_poll_until = Instant::now() + Duration::from_millis(600);
                        st_in.perform_action("seek", Some(&format!("{clamped:.2}")));
                    }
                });
                st.seek_debounce_src = Some(src);
            }
        });

        // Volume slider smooth 144Hz scrubbing
        let rc = state_rc.clone();
        let syncing_vol_cb = syncing_volume.clone();
        vol_scale.connect_value_changed(move |scale| {
            if syncing_vol_cb.get() {
                return;
            }
            let mut st = rc.borrow_mut();
            let val = scale.value().round().clamp(0.0, 100.0) as i32;
            let src_kind = st.vol_source;
            st.update_vol_labels(val, false, src_kind);
            st.ignore_vol_poll_until = Instant::now() + Duration::from_millis(500);
            if let Some(src) = st.vol_debounce_src.take() {
                src.remove();
            }
            let rc_inner = rc.clone();
            let src = glib::timeout_add_local_once(Duration::from_millis(40), move || {
                let mut st_in = rc_inner.borrow_mut();
                st_in.vol_debounce_src = None;
                let vs = st_in.vol_source;
                match vs {
                    VolumeSource::Mpd | VolumeSource::Mpris => {
                        if !st_in.perform_action("volume", Some(&val.to_string()))
                            && vs == VolumeSource::Mpris
                        {
                            st_in.vol_source = VolumeSource::Wpctl;
                            thread::spawn(move || mpris::set_wpctl_volume(val));
                        }
                    }
                    VolumeSource::Wpctl => {
                        thread::spawn(move || mpris::set_wpctl_volume(val));
                    }
                    VolumeSource::MpdNa => {}
                }
            });
            st.vol_debounce_src = Some(src);
        });

        // Pump internal worker events on GLib main context
        let rc_ev = state_rc.clone();
        let app_ev = app.clone();
        glib::spawn_future_local(async move {
            while let Ok(ev) = internal_rx.recv().await {
                match ev {
                    InternalEvent::MpdUpdated(media) => {
                        let mut st = rc_ev.borrow_mut();
                        st.mpd_media = media;
                        st.recompute_active_media();
                        drop(st);
                        AppState::ensure_ticker_with_rc(&rc_ev);
                    }
                    InternalEvent::ArtDecoded { token, url, img } => {
                        rc_ev.borrow_mut().on_art_decoded(token, url, img);
                    }
                    InternalEvent::PlaylistSwitched => {
                        let mut st = rc_ev.borrow_mut();
                        st.switching_playlist = false;
                        st.ignore_seek_poll_until = Instant::now();
                        drop(st);
                        // Also refresh MPD immediately in case idle event hasn't arrived yet
                        let tx = rc_ev.borrow().internal_tx.clone();
                        thread::spawn(move || {
                            let m = mpd::fetch_mpd_state_once();
                            let _ = tx.send_blocking(InternalEvent::MpdUpdated(m));
                        });
                    }
                    InternalEvent::ActionCompleted => {
                        // Trigger immediate refresh for snappy feedback
                        let tx = rc_ev.borrow().internal_tx.clone();
                        thread::spawn(move || {
                            let m = mpd::fetch_mpd_state_once();
                            let _ = tx.send_blocking(InternalEvent::MpdUpdated(m));
                        });
                    }
                    InternalEvent::Shutdown => {
                        ipc::cleanup_socket();
                        app_ev.quit();
                        break;
                    }
                }
            }
        });

        // Pump IPC requests on GLib main context
        let rc_ipc = state_rc.clone();
        glib::spawn_future_local(async move {
            while let Ok(req) = ipc_rx.recv().await {
                match req {
                    DaemonRequest::Toggle { reply } => {
                        AppState::toggle_popover_rc(&rc_ipc);
                        let _ = reply.send(());
                    }
                    DaemonRequest::ReloadTheme { reply } => {
                        rc_ipc.borrow().theme.reload(false);
                        let _ = reply.send(());
                    }
                    DaemonRequest::Action {
                        action,
                        value,
                        reply,
                    } => {
                        let ok = rc_ipc
                            .borrow_mut()
                            .perform_action(&action, value.as_deref());
                        let _ = reply.send(ok);
                    }
                    DaemonRequest::SwitchPlaylist { playlist, reply } => {
                        let ok = rc_ipc.borrow_mut().trigger_playlist_switch(playlist);
                        let _ = reply.send(ok);
                    }
                    DaemonRequest::StatusJson { reply } => {
                        let json = {
                            let st = rc_ipc.borrow();
                            serde_json::to_string_pretty(&st.active_media)
                                .unwrap_or_else(|_| "null".to_string())
                        };
                        let _ = reply.send(json);
                    }
                    DaemonRequest::ThemeInfo { reply } => {
                        let json = {
                            let st = rc_ipc.borrow();
                            let info = st.theme.info(st.is_visible());
                            serde_json::to_string_pretty(&info)
                                .unwrap_or_else(|_| "{}".to_string())
                        };
                        let _ = reply.send(json);
                    }
                    DaemonRequest::WaybarOnce { max_len, reply } => {
                        let json = {
                            let st = rc_ipc.borrow();
                            format_waybar_json(st.active_media.as_ref(), max_len)
                        };
                        let _ = reply.send(json);
                    }
                    DaemonRequest::AddWaybarSubscriber { stream, max_len } => {
                        rc_ipc.borrow_mut().add_waybar_subscriber(stream, max_len);
                    }
                }
            }
        });

        // Clean shutdown on SIGTERM / SIGINT via blocked sigset + sigwait thread
        spawn_signal_waiter(sig_tx_ready, internal_tx.clone());
    });

    app.run_with_args::<&str>(&[]);
    ipc::cleanup_socket();
    let code = *exit_code.borrow();
    code
}

fn install_signal_mask() -> libc::sigset_t {
    unsafe {
        let mut set: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        libc::sigaddset(&mut set, libc::SIGTERM);
        libc::sigaddset(&mut set, libc::SIGINT);
        libc::pthread_sigmask(libc::SIG_BLOCK, &set, std::ptr::null_mut());
        set
    }
}

fn spawn_signal_waiter(set: libc::sigset_t, tx: async_channel::Sender<InternalEvent>) {
    let _ = thread::Builder::new()
        .name("sigwait".to_string())
        .spawn(move || unsafe {
            let mut sig: libc::c_int = 0;
            if libc::sigwait(&set, &mut sig) == 0 {
                let _ = tx.send_blocking(InternalEvent::Shutdown);
            }
        });
}
