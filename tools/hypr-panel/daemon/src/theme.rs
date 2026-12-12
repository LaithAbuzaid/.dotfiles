//! Unified GTK4-native CSS & dual-layer live theme hot-reload for Media and Audio popovers.

use crate::state::xdg_config_home;
use gtk4::gdk;
use gtk4::gio;
use gtk4::glib;
use gtk4::prelude::*;
use serde::Serialize;
use std::cell::RefCell;
use std::fs;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

const APP_CSS: &str = r#"
window#media-popover-window,
window#media-popover-window.background,
window#audio-popover-window,
window#audio-popover-window.background {
    background-color: transparent;
    background-image: none;
    box-shadow: none;
    font-family: "JetBrainsMono Nerd Font", monospace;
}

#backdrop,
#audio-backdrop {
    background-color: transparent;
}

#media-card,
#audio-card {
    background-color: @bg_surface;
    border: 2px solid @accent_primary;
    border-radius: 12px;
    padding: 15px 16px;
    color: @text_primary;
}

/* ==================== MEDIA POPOVER ==================== */

#art-frame {
    background-color: @bg_base;
    border: 1px solid @border_inactive;
    border-radius: 10px;
}

#art-fallback-icon {
    color: @accent_primary;
    font-size: 28px;
}

#status-label {
    color: @accent_hover;
    font-size: 9px;
    font-weight: 700;
    letter-spacing: 0.7px;
}

#status-label.paused {
    color: @text_secondary;
}

#status-label.stopped {
    color: @text_muted;
}

#track-title {
    color: @text_primary;
    font-size: 13px;
    font-weight: 700;
}

#track-artist {
    color: @text_secondary;
    font-size: 11px;
}

#track-album {
    color: @text_muted;
    font-size: 10px;
}

#divider,
#audio-divider {
    background-color: @bg_overlay;
    min-height: 1px;
}

button.media-btn {
    background-color: @bg_elevated;
    background-image: none;
    color: @text_primary;
    border: 1px solid @border_inactive;
    border-radius: 7px;
    padding: 4px 10px;
    min-height: 28px;
    min-width: 34px;
    font-size: 14px;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.media-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @text_primary;
}

button.media-btn:active {
    background-color: @bg_selection;
}

button.media-btn:disabled {
    color: @text_muted;
    border-color: @bg_overlay;
    background-color: @bg_surface;
}

button.play-btn {
    background-color: @accent_primary;
    background-image: none;
    color: @on_accent;
    border: 1px solid @accent_bright;
    border-radius: 8px;
    padding: 4px 16px;
    min-height: 30px;
    min-width: 44px;
    font-size: 15px;
    font-weight: 700;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.play-btn:hover {
    background-color: @accent_bright;
    border-color: @accent_bright;
    color: @on_accent;
}

button.play-btn:active {
    background-color: @accent_hover;
}

button.play-btn:disabled {
    background-color: @bg_overlay;
    border-color: @border_inactive;
    color: @text_muted;
}

button.loop-btn,
button.shuffle-btn {
    color: @text_muted;
    font-size: 13px;
}

button.loop-btn.loop-active,
button.shuffle-btn.shuffle-active {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @accent_bright;
}

button.loop-btn.loop-track {
    background-color: @accent_primary;
    border-color: @accent_bright;
    color: @on_accent;
}

#vol-icon {
    color: @accent_hover;
    font-size: 13px;
    min-width: 18px;
}

#vol-icon.muted {
    color: @text_muted;
}

#vol-pct {
    color: @text_secondary;
    font-size: 10px;
    min-width: 34px;
}

scale#vol-scale,
scale#seek-scale,
scale#master-scale {
    padding: 6px 0;
}

scale#vol-scale trough {
    background-color: @bg_base;
    background-image: none;
    border: 1px solid @border_inactive;
    border-radius: 4px;
    min-height: 6px;
    box-shadow: none;
}

scale#vol-scale trough > highlight {
    background-color: @accent_primary;
    background-image: none;
    border-radius: 4px;
    min-height: 6px;
}

scale#vol-scale trough > slider {
    background-color: @text_primary;
    background-image: none;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 14px;
    min-height: 14px;
    margin: -5px 0;
    box-shadow: none;
    transition: background-color 120ms ease, border-color 120ms ease;
}

scale#vol-scale trough > slider:hover {
    background-color: @accent_bright;
    border-color: @text_primary;
}

#seek-pos,
#seek-dur {
    color: @text_secondary;
    font-size: 10px;
    font-weight: 600;
    min-width: 34px;
}

#seek-pos.disabled,
#seek-dur.disabled {
    color: @text_muted;
}

scale#seek-scale trough {
    background-color: @bg_base;
    background-image: none;
    border: 1px solid @border_inactive;
    border-radius: 3px;
    min-height: 4px;
    box-shadow: none;
}

scale#seek-scale trough > highlight {
    background-color: @accent_primary;
    background-image: none;
    border-radius: 3px;
    min-height: 4px;
}

scale#seek-scale:disabled trough > highlight {
    background-color: @bg_overlay;
}

scale#seek-scale trough > slider {
    background-color: @text_primary;
    background-image: none;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 11px;
    min-height: 11px;
    margin: -4px 0;
    box-shadow: none;
    transition: background-color 120ms ease, border-color 120ms ease;
}

scale#seek-scale trough > slider:hover {
    background-color: @accent_bright;
    border-color: @text_primary;
}

scale#seek-scale:disabled trough > slider {
    background-color: @bg_overlay;
    border-color: @border_inactive;
}

#playlist-switcher {
    margin-top: 2px;
}

button.playlist-btn {
    background-color: @bg_elevated;
    background-image: none;
    color: @text_secondary;
    border: 1px solid @border_inactive;
    border-radius: 7px;
    padding: 2px 8px;
    min-height: 26px;
    font-size: 11px;
    font-weight: 600;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.playlist-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @text_primary;
}

button.playlist-btn:active {
    background-color: @bg_selection;
}

button.playlist-btn.playlist-active {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @accent_bright;
}

button.playlist-btn.playlist-active:hover {
    background-color: @bg_selection;
    border-color: @accent_bright;
    color: @accent_bright;
}

/* ==================== AUDIO POPOVER ==================== */

#audio-header-title {
    color: @accent_hover;
    font-size: 10px;
    font-weight: 700;
    letter-spacing: 0.8px;
}

#audio-section-title {
    color: @text_muted;
    font-size: 9px;
    font-weight: 700;
    letter-spacing: 0.7px;
}

button.hdr-btn {
    background-color: @bg_elevated;
    background-image: none;
    color: @text_secondary;
    border: 1px solid @border_inactive;
    border-radius: 6px;
    padding: 3px 8px;
    min-height: 24px;
    font-size: 11px;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.hdr-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @text_primary;
}

button.hdr-btn.mic-muted {
    background-color: @border_inactive;
    border-color: @accent_primary;
    color: @accent_bright;
    font-weight: 700;
}

button.mixer-btn {
    padding: 3px 7px;
    min-width: 26px;
    font-size: 12px;
}

button.mute-btn {
    background-color: @bg_elevated;
    background-image: none;
    color: @accent_hover;
    border: 1px solid @border_inactive;
    border-radius: 7px;
    padding: 4px 8px;
    min-width: 32px;
    min-height: 28px;
    font-size: 14px;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.mute-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @accent_bright;
}

button.mute-btn.muted {
    background-color: @accent_primary;
    border-color: @accent_bright;
    color: @on_accent;
}

#audio-vol-pct {
    color: @text_primary;
    font-size: 11px;
    font-weight: 600;
    min-width: 36px;
}

#audio-vol-pct.muted {
    color: @accent_bright;
}

scale#master-scale trough {
    background-color: @bg_base;
    background-image: none;
    border: 1px solid @border_inactive;
    border-radius: 4px;
    min-height: 7px;
    box-shadow: none;
}

scale#master-scale trough > highlight {
    background-color: @accent_primary;
    background-image: none;
    border-radius: 4px;
    min-height: 7px;
}

scale#master-scale.muted trough > highlight {
    background-color: @text_muted;
}

scale#master-scale trough > slider {
    background-color: @text_primary;
    background-image: none;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 15px;
    min-height: 15px;
    margin: -5px 0;
    box-shadow: none;
    transition: background-color 120ms ease, border-color 120ms ease;
}

scale#master-scale trough > slider:hover {
    background-color: @accent_bright;
    border-color: @text_primary;
}

button.sink-btn {
    background-color: @bg_elevated;
    background-image: none;
    color: @text_secondary;
    border: 1px solid @bg_overlay;
    border-radius: 7px;
    padding: 6px 10px;
    min-height: 30px;
    font-size: 11px;
    box-shadow: none;
    text-shadow: none;
    outline: none;
    transition: background-color 120ms ease, border-color 120ms ease, color 120ms ease;
}

button.sink-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_muted;
    color: @text_primary;
}

button.sink-btn.active {
    background-color: @border_inactive;
    border-color: @accent_primary;
    color: @text_primary;
    font-weight: 700;
}

#sink-icon {
    color: @text_secondary;
    font-size: 13px;
    min-width: 18px;
}

button.sink-btn.active #sink-icon {
    color: @accent_bright;
}

#sink-dot {
    color: @accent_bright;
    font-size: 10px;
}

#empty-label {
    color: @text_muted;
    font-size: 11px;
    padding: 4px 2px;
}
"#;

const FALLBACK_COLORS: &str = r#"
@define-color bg_base #090708;
@define-color bg_surface #110C0E;
@define-color bg_elevated #1A1215;
@define-color bg_overlay #24181C;
@define-color bg_selection #2F2025;
@define-color border_active_start #C81018;
@define-color border_active_end #6B0F16;
@define-color border_inactive #3D0A0E;
@define-color border_subtle #2F2025;
@define-color accent_primary #C81018;
@define-color accent_secondary #3D0A0E;
@define-color accent_bright #F24455;
@define-color accent_muted #6B0F16;
@define-color accent_hover #D91E2A;
@define-color on_accent #EAE0E0;
@define-color text_primary #EAE0E0;
@define-color text_secondary #A69295;
@define-color text_muted #6E5B5E;
@define-color status_ok #6EA87B;
@define-color status_warn #D49B54;
@define-color status_err #F24455;
@define-color status_info #6E8CA8;
"#;

#[derive(Debug, Clone, Serialize)]
pub struct ThemeInfo {
    pub pid: u32,
    pub theme_header: String,
    pub accent_primary: String,
    pub css_errors: u64,
    pub reload_count: u64,
    pub media_visible: bool,
    pub audio_visible: bool,
}

pub fn themes_dir() -> PathBuf {
    xdg_config_home().join("hypr/themes")
}

pub fn current_dir() -> PathBuf {
    themes_dir().join("current")
}

pub fn popover_colors_path() -> PathBuf {
    current_dir().join("popover-colors.css")
}

struct ThemeInner {
    provider: gtk4::CssProvider,
    last_palette_css: String,
    theme_header: String,
    accent_primary: String,
    css_errors: u64,
    reload_count: u64,
    debounce_source: Option<glib::SourceId>,
    themes_monitor: Option<gio::FileMonitor>,
    current_monitor: Option<gio::FileMonitor>,
}

#[derive(Clone)]
pub struct ThemeManager {
    inner: Rc<RefCell<ThemeInner>>,
}

impl ThemeManager {
    pub fn new() -> Self {
        let provider = gtk4::CssProvider::new();
        let inner = Rc::new(RefCell::new(ThemeInner {
            provider: provider.clone(),
            last_palette_css: String::new(),
            theme_header: String::new(),
            accent_primary: String::new(),
            css_errors: 0,
            reload_count: 0,
            debounce_source: None,
            themes_monitor: None,
            current_monitor: None,
        }));

        let err_inner = inner.clone();
        provider.connect_parsing_error(move |_prov, section, err| {
            err_inner.borrow_mut().css_errors += 1;
            eprintln!(
                "[hypr-panel] CSS parse error at {:?}: {}",
                section.to_string(),
                err.message()
            );
        });

        if let Some(display) = gdk::Display::default() {
            gtk4::style_context_add_provider_for_display(
                &display,
                &provider,
                gtk4::STYLE_PROVIDER_PRIORITY_USER + 1,
            );
        }

        let mgr = Self { inner };
        mgr.reload(true);
        mgr.install_monitors();
        mgr
    }

    pub fn reload(&self, force: bool) {
        let palette_css = fs::read_to_string(popover_colors_path())
            .ok()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| FALLBACK_COLORS.to_string());

        let mut inner = self.inner.borrow_mut();
        if !force && inner.last_palette_css == palette_css {
            return;
        }

        let header = palette_css
            .lines()
            .find(|l| l.contains("Active Theme:"))
            .map(|l| {
                l.trim()
                    .trim_start_matches("/*")
                    .trim_end_matches("*/")
                    .trim()
                    .to_string()
            })
            .unwrap_or_else(|| "Fallback".to_string());

        let accent = palette_css
            .lines()
            .find_map(|l| {
                l.trim()
                    .strip_prefix("@define-color accent_primary ")
                    .map(|rest| rest.trim_end_matches(';').trim().to_string())
            })
            .unwrap_or_default();

        let full_css = format!("{palette_css}\n{APP_CSS}");
        inner.provider.load_from_string(&full_css);
        inner.last_palette_css = palette_css;
        inner.theme_header = header;
        inner.accent_primary = accent;
        inner.reload_count += 1;
    }

    pub fn info(&self, media_visible: bool, audio_visible: bool) -> ThemeInfo {
        let inner = self.inner.borrow();
        ThemeInfo {
            pid: std::process::id(),
            theme_header: inner.theme_header.clone(),
            accent_primary: inner.accent_primary.clone(),
            css_errors: inner.css_errors,
            reload_count: inner.reload_count,
            media_visible,
            audio_visible,
        }
    }

    fn schedule_debounced_reload(&self) {
        let mut inner = self.inner.borrow_mut();
        if let Some(src) = inner.debounce_source.take() {
            src.remove();
        }
        let mgr = self.clone();
        let src = glib::timeout_add_local_once(Duration::from_millis(30), move || {
            mgr.inner.borrow_mut().debounce_source = None;
            mgr.reload(false);
        });
        inner.debounce_source = Some(src);
    }

    fn attach_current_monitor(&self) {
        let cur_file = gio::File::for_path(current_dir());
        let Ok(mon) = cur_file.monitor_directory(gio::FileMonitorFlags::NONE, gio::Cancellable::NONE)
        else {
            return;
        };
        let mgr = self.clone();
        mon.connect_changed(move |_mon, file, _other, event| {
            let is_target = file
                .basename()
                .is_some_and(|b| b.as_os_str() == "popover-colors.css");
            if is_target
                && matches!(
                    event,
                    gio::FileMonitorEvent::Changed
                        | gio::FileMonitorEvent::ChangesDoneHint
                        | gio::FileMonitorEvent::Created
                        | gio::FileMonitorEvent::MovedIn
                )
            {
                mgr.schedule_debounced_reload();
            }
        });
        self.inner.borrow_mut().current_monitor = Some(mon);
    }

    fn install_monitors(&self) {
        self.attach_current_monitor();

        let parent_file = gio::File::for_path(themes_dir());
        if let Ok(mon) =
            parent_file.monitor_directory(gio::FileMonitorFlags::NONE, gio::Cancellable::NONE)
        {
            let mgr = self.clone();
            mon.connect_changed(move |_mon, file, _other, event| {
                let is_current = file.basename().is_some_and(|b| b.as_os_str() == "current");
                if is_current
                    && matches!(
                        event,
                        gio::FileMonitorEvent::Changed
                            | gio::FileMonitorEvent::ChangesDoneHint
                            | gio::FileMonitorEvent::Created
                            | gio::FileMonitorEvent::MovedIn
                            | gio::FileMonitorEvent::AttributeChanged
                    )
                {
                    mgr.attach_current_monitor();
                    mgr.schedule_debounced_reload();
                }
            });
            self.inner.borrow_mut().themes_monitor = Some(mon);
        }
    }
}
