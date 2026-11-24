#!/usr/bin/env python3
"""Noir Obsidian & Blood Crimson mini media player popover for Waybar."""

import ctypes

# Load libgtk-layer-shell before GTK/GI so Wayland layer-shell symbols resolve first.
ctypes.CDLL("libgtk-layer-shell.so")

import atexit
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
gi.require_version("GLibUnix", "2.0")
gi.require_version("GtkLayerShell", "0.1")
gi.require_version("Pango", "1.0")

from gi.repository import Gdk, GdkPixbuf, GLib, GLibUnix, Gtk, GtkLayerShell, Pango
from PIL import Image, ImageDraw, ImageOps

RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
PID_FILE = os.path.join(RUNTIME_DIR, "media-popover.pid")
CACHE_DIR = os.path.expanduser("~/.cache/media-popover/art")
THEME_COLORS_CSS = os.path.expanduser(
    "~/.config/hypr/themes/current/popover-colors.css"
)
ART_SIZE = 80
ART_RADIUS = 10

CSS = """
window {
    background-color: transparent;
    font-family: "JetBrainsMono Nerd Font", monospace;
}

#popover-card {
    background-color: @bg_surface;
    border: 2px solid @accent_primary;
    border-radius: 10px;
    padding: 14px;
    color: @text_primary;
}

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
    letter-spacing: 0.6px;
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

#divider {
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
}

button.media-btn:hover {
    background-color: @bg_overlay;
    border-color: @accent_primary;
    color: @text_primary;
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
}

button.play-btn:hover {
    background-color: @accent_bright;
    border-color: @accent_bright;
    color: @on_accent;
}

button.play-btn:disabled {
    background-color: @bg_overlay;
    border-color: @border_inactive;
    color: @text_muted;
}

button.loop-btn {
    color: @text_muted;
    font-size: 13px;
}

button.loop-btn.loop-active {
    background-color: @border_inactive;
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

scale#vol-scale trough {
    background-color: @bg_base;
    border: 1px solid @border_inactive;
    border-radius: 4px;
    min-height: 6px;
}

scale#vol-scale highlight {
    background-color: @accent_primary;
    border-radius: 4px;
    min-height: 6px;
}

scale#vol-scale slider {
    background-color: @text_primary;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 14px;
    min-height: 14px;
    margin: -5px 0;
    box-shadow: none;
}

scale#vol-scale slider:hover {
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
    border: 1px solid @border_inactive;
    border-radius: 3px;
    min-height: 4px;
}

scale#seek-scale highlight {
    background-color: @accent_primary;
    border-radius: 3px;
    min-height: 4px;
}

scale#seek-scale:disabled highlight {
    background-color: @bg_overlay;
}

scale#seek-scale slider {
    background-color: @text_primary;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 11px;
    min-height: 11px;
    margin: -4px 0;
    box-shadow: none;
}

scale#seek-scale slider:hover {
    background-color: @accent_bright;
    border-color: @text_primary;
}

scale#seek-scale:disabled slider {
    background-color: @bg_overlay;
    border-color: @border_inactive;
}
"""


def format_timestamp(seconds):
    if seconds is None or seconds < 0:
        return "--:--"
    total = max(0, int(round(seconds)))
    hours = total // 3600
    mins = (total % 3600) // 60
    secs = total % 60
    if hours > 0:
        return f"{hours}:{mins:02d}:{secs:02d}"
    return f"{mins}:{secs:02d}"


def load_themed_css():
    try:
        with open(THEME_COLORS_CSS, encoding="utf-8") as fh:
            return fh.read() + "\n" + CSS
    except OSError:
        return CSS


def run_cmd(args, timeout=1.5):
    try:
        res = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=timeout,
            check=False,
        )
        return res.returncode, res.stdout.strip()
    except Exception:
        return 1, ""


def is_our_pid(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            cmd = f.read().replace(b"\x00", b" ").decode("utf-8", errors="ignore")
        return "media-popover.py" in cmd
    except OSError:
        return False


def toggle_existing_instance():
    if not os.path.exists(PID_FILE):
        return False
    try:
        with open(PID_FILE, encoding="utf-8") as f:
            old_pid = int(f.read().strip())
    except (OSError, ValueError):
        return False
    if old_pid == os.getpid() or not is_our_pid(old_pid):
        return False
    try:
        os.kill(old_pid, signal.SIGTERM)
    except ProcessLookupError:
        return False
    for _ in range(15):
        if not is_our_pid(old_pid):
            break
        time.sleep(0.02)
    try:
        if os.path.exists(PID_FILE):
            with open(PID_FILE, encoding="utf-8") as f:
                if f.read().strip() == str(old_pid):
                    os.unlink(PID_FILE)
    except OSError:
        pass
    return True


def write_pid():
    with open(PID_FILE, "w", encoding="utf-8") as f:
        f.write(str(os.getpid()))


def remove_own_pid():
    try:
        if os.path.exists(PID_FILE):
            with open(PID_FILE, encoding="utf-8") as f:
                if f.read().strip() == str(os.getpid()):
                    os.unlink(PID_FILE)
    except OSError:
        pass


def make_rounded_pixbuf(img_path, size=ART_SIZE, radius=ART_RADIUS):
    with Image.open(img_path) as im:
        im = im.convert("RGBA")
        im = ImageOps.fit(im, (size, size), method=Image.Resampling.LANCZOS)
        mask = Image.new("L", (size, size), 0)
        draw = ImageDraw.Draw(mask)
        draw.rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
        alpha = im.getchannel("A")
        combined = Image.composite(alpha, Image.new("L", (size, size), 0), mask)
        im.putalpha(combined)
        raw = im.tobytes()
    return GdkPixbuf.Pixbuf.new_from_bytes(
        GLib.Bytes.new(raw),
        GdkPixbuf.Colorspace.RGB,
        True,
        8,
        size,
        size,
        size * 4,
    )


def set_layer_active_monitor(win):
    display = Gdk.Display.get_default()
    if display is None:
        return
    n_mons = display.get_n_monitors()
    if n_mons <= 1:
        return
    target = None
    rc, raw = run_cmd(["hyprctl", "monitors", "-j"], timeout=0.6)
    if rc == 0 and raw:
        try:
            mons = json.loads(raw)
            focused = next((m for m in mons if m.get("focused")), None)
            if focused:
                fx, fy = int(focused.get("x", 0)), int(focused.get("y", 0))
                for i in range(n_mons):
                    gm = display.get_monitor(i)
                    geo = gm.get_geometry()
                    if geo.x == fx and geo.y == fy:
                        target = gm
                        break
        except Exception:
            pass
    if target is None:
        target = display.get_primary_monitor() or display.get_monitor(0)
    if target is not None:
        GtkLayerShell.set_monitor(win, target)


class MediaPopover(Gtk.Window):
    def __init__(self):
        super().__init__(type=Gtk.WindowType.TOPLEVEL)
        self.set_title("Media Player")
        self.set_decorated(False)
        self.set_app_paintable(True)
        screen = self.get_screen()
        visual = screen.get_rgba_visual()
        if visual is not None:
            self.set_visual(visual)

        GtkLayerShell.init_for_window(self)
        GtkLayerShell.set_namespace(self, "media-popover")
        GtkLayerShell.set_layer(self, GtkLayerShell.Layer.TOP)
        set_layer_active_monitor(self)
        GtkLayerShell.set_exclusive_zone(self, 0)
        GtkLayerShell.set_keyboard_mode(self, GtkLayerShell.KeyboardMode.ON_DEMAND)
        for edge in (
            GtkLayerShell.Edge.TOP,
            GtkLayerShell.Edge.BOTTOM,
            GtkLayerShell.Edge.LEFT,
            GtkLayerShell.Edge.RIGHT,
        ):
            GtkLayerShell.set_anchor(self, edge, True)

        self._apply_css()

        self._current_art_url = ""
        self._art_token = 0
        self._active_player = ""
        self._syncing_volume = False
        self._vol_source = "mpris"
        self._vol_debounce_id = None
        self._ignore_vol_poll_until = 0.0
        self._duration_sec = 0.0
        self._seekable = False
        self._syncing_seek = False
        self._seeking_drag = False
        self._seek_debounce_id = None
        self._ignore_seek_poll_until = 0.0
        self._current_loop = "None"
        self._loop_supported = True

        self._build_ui()

        self.connect("key-press-event", self._on_key_press)
        self.connect("destroy", self._on_destroy)

        self._poll_id = None

    def start(self):
        self.show_all()
        self.refresh_state()
        if self._poll_id is None:
            self._poll_id = GLib.timeout_add(1000, self.refresh_state)

    def _apply_css(self):
        provider = Gtk.CssProvider()
        provider.load_from_data(load_themed_css().encode("utf-8"))
        Gtk.StyleContext.add_provider_for_screen(
            Gdk.Screen.get_default(),
            provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION,
        )

    def _build_ui(self):
        backdrop = Gtk.EventBox()
        backdrop.set_visible_window(True)
        backdrop.connect("button-press-event", self._on_backdrop_click)
        self.add(backdrop)

        align_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        align_box.set_halign(Gtk.Align.CENTER)
        align_box.set_valign(Gtk.Align.START)
        align_box.set_margin_top(6)
        backdrop.add(align_box)

        card_event = Gtk.EventBox()
        card_event.set_visible_window(True)
        card_event.connect("button-press-event", lambda _w, _e: True)
        align_box.add(card_event)

        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        card.set_name("popover-card")
        card.set_size_request(360, -1)
        card_event.add(card)

        # Top row: album art + metadata
        top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        card.pack_start(top_row, False, False, 0)

        art_frame = Gtk.Box()
        art_frame.set_name("art-frame")
        art_frame.set_size_request(ART_SIZE, ART_SIZE)
        top_row.pack_start(art_frame, False, False, 0)

        self.art_stack = Gtk.Stack()
        self.art_stack.set_size_request(ART_SIZE, ART_SIZE)
        art_frame.pack_start(self.art_stack, True, True, 0)

        fallback_lbl = Gtk.Label(label="󰎈")
        fallback_lbl.set_name("art-fallback-icon")
        fallback_lbl.set_halign(Gtk.Align.CENTER)
        fallback_lbl.set_valign(Gtk.Align.CENTER)
        self.art_stack.add_named(fallback_lbl, "fallback")
        fallback_lbl.show()

        self.art_image = Gtk.Image()
        self.art_image.set_size_request(ART_SIZE, ART_SIZE)
        self.art_stack.add_named(self.art_image, "image")
        self.art_image.show()
        self.art_stack.set_visible_child_name("fallback")

        meta_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
        meta_box.set_valign(Gtk.Align.CENTER)
        meta_box.set_hexpand(True)
        top_row.pack_start(meta_box, True, True, 0)

        self.status_lbl = Gtk.Label(label="NO ACTIVE MEDIA")
        self.status_lbl.set_name("status-label")
        self.status_lbl.set_xalign(0.0)
        self.status_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        self.status_lbl.set_max_width_chars(28)
        meta_box.pack_start(self.status_lbl, False, False, 0)

        self.title_lbl = Gtk.Label(label="Nothing Playing")
        self.title_lbl.set_name("track-title")
        self.title_lbl.set_xalign(0.0)
        self.title_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        self.title_lbl.set_max_width_chars(23)
        meta_box.pack_start(self.title_lbl, False, False, 0)

        self.artist_lbl = Gtk.Label(label="Open Spotify or another player")
        self.artist_lbl.set_name("track-artist")
        self.artist_lbl.set_xalign(0.0)
        self.artist_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        self.artist_lbl.set_max_width_chars(27)
        meta_box.pack_start(self.artist_lbl, False, False, 0)

        self.album_lbl = Gtk.Label(label="")
        self.album_lbl.set_name("track-album")
        self.album_lbl.set_xalign(0.0)
        self.album_lbl.set_ellipsize(Pango.EllipsizeMode.END)
        self.album_lbl.set_max_width_chars(29)
        meta_box.pack_start(self.album_lbl, False, False, 0)

        divider = Gtk.Box()
        divider.set_name("divider")
        card.pack_start(divider, False, False, 0)

        # Seek row: Elapsed | Interactive Scrubber | Duration
        seek_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        card.pack_start(seek_row, False, False, 0)

        self.pos_lbl = Gtk.Label(label="--:--")
        self.pos_lbl.set_name("seek-pos")
        self.pos_lbl.set_xalign(0.0)
        seek_row.pack_start(self.pos_lbl, False, False, 0)

        self.seek_adj = Gtk.Adjustment(
            value=0.0, lower=0.0, upper=100.0, step_increment=1.0, page_increment=5.0
        )
        self.seek_scale = Gtk.Scale(
            orientation=Gtk.Orientation.HORIZONTAL, adjustment=self.seek_adj
        )
        self.seek_scale.set_name("seek-scale")
        self.seek_scale.set_draw_value(False)
        self.seek_scale.set_hexpand(True)
        self.seek_scale.set_sensitive(False)
        self.seek_scale.connect("button-press-event", self._on_seek_press)
        self.seek_scale.connect("button-release-event", self._on_seek_release)
        self.seek_scale.connect("value-changed", self._on_seek_changed)
        seek_row.pack_start(self.seek_scale, True, True, 0)

        self.dur_lbl = Gtk.Label(label="--:--")
        self.dur_lbl.set_name("seek-dur")
        self.dur_lbl.set_xalign(1.0)
        seek_row.pack_start(self.dur_lbl, False, False, 0)

        # Controls row: Prev | Play/Pause | Next | Repeat
        ctrl_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        ctrl_row.set_halign(Gtk.Align.CENTER)
        card.pack_start(ctrl_row, False, False, 0)

        self.prev_btn = Gtk.Button(label="󰒮")
        self.prev_btn.get_style_context().add_class("media-btn")
        self.prev_btn.set_tooltip_text("Previous Track")
        self.prev_btn.connect("clicked", self._on_prev)
        ctrl_row.pack_start(self.prev_btn, False, False, 0)

        self.play_btn = Gtk.Button(label="󰐊")
        self.play_btn.get_style_context().add_class("play-btn")
        self.play_btn.set_tooltip_text("Play / Pause")
        self.play_btn.connect("clicked", self._on_play_pause)
        ctrl_row.pack_start(self.play_btn, False, False, 0)

        self.next_btn = Gtk.Button(label="󰒭")
        self.next_btn.get_style_context().add_class("media-btn")
        self.next_btn.set_tooltip_text("Next Track")
        self.next_btn.connect("clicked", self._on_next)
        ctrl_row.pack_start(self.next_btn, False, False, 0)

        self.loop_btn = Gtk.Button(label="󰑗")
        self.loop_btn.get_style_context().add_class("media-btn")
        self.loop_btn.get_style_context().add_class("loop-btn")
        self.loop_btn.set_tooltip_text("Repeat: Off")
        self.loop_btn.connect("clicked", self._on_cycle_loop)
        ctrl_row.pack_start(self.loop_btn, False, False, 0)

        # Volume row
        vol_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        card.pack_start(vol_row, False, False, 0)

        self.vol_icon = Gtk.Label(label="󰕾")
        self.vol_icon.set_name("vol-icon")
        vol_row.pack_start(self.vol_icon, False, False, 0)

        adj = Gtk.Adjustment(value=50, lower=0, upper=100, step_increment=2, page_increment=10)
        self.vol_scale = Gtk.Scale(orientation=Gtk.Orientation.HORIZONTAL, adjustment=adj)
        self.vol_scale.set_name("vol-scale")
        self.vol_scale.set_draw_value(False)
        self.vol_scale.set_hexpand(True)
        self.vol_scale.connect("value-changed", self._on_volume_changed)
        vol_row.pack_start(self.vol_scale, True, True, 0)

        self.vol_pct = Gtk.Label(label="50%")
        self.vol_pct.set_name("vol-pct")
        self.vol_pct.set_xalign(1.0)
        vol_row.pack_start(self.vol_pct, False, False, 0)

    def _on_backdrop_click(self, _widget, _event):
        self.close_app()
        return True

    def _on_key_press(self, _widget, event):
        if event.keyval == Gdk.KEY_Escape:
            self.close_app()
            return True
        return False

    def _on_destroy(self, *_args):
        if getattr(self, "_poll_id", None):
            GLib.source_remove(self._poll_id)
            self._poll_id = None
        if getattr(self, "_vol_debounce_id", None):
            GLib.source_remove(self._vol_debounce_id)
            self._vol_debounce_id = None
        if getattr(self, "_seek_debounce_id", None):
            GLib.source_remove(self._seek_debounce_id)
            self._seek_debounce_id = None
        remove_own_pid()
        if Gtk.main_level() > 0:
            Gtk.main_quit()

    def close_app(self):
        remove_own_pid()
        self.destroy()
        return False

    def _pctl(self, *args):
        if self._active_player:
            return ["playerctl", "-p", self._active_player, *args]
        return ["playerctl", *args]

    def _schedule_quick_refresh(self):
        GLib.timeout_add(150, self._one_shot_refresh)

    def _one_shot_refresh(self):
        self.refresh_state()
        return False

    def _on_prev(self, _btn):
        run_cmd(self._pctl("previous"))
        self._schedule_quick_refresh()

    def _on_play_pause(self, _btn):
        run_cmd(self._pctl("play-pause"))
        self._schedule_quick_refresh()

    def _on_next(self, _btn):
        run_cmd(self._pctl("next"))
        self._schedule_quick_refresh()

    def _on_cycle_loop(self, _btn):
        if not self._loop_supported:
            return
        order = {"None": "Playlist", "Playlist": "Track", "Track": "None"}
        nxt = order.get(self._current_loop, "Playlist")
        rc, _ = run_cmd(self._pctl("loop", nxt))
        if rc == 0:
            self._apply_loop_ui(nxt, True)
        self._schedule_quick_refresh()

    def _on_seek_press(self, _scale, _event):
        if not self._seekable:
            return False
        self._seeking_drag = True
        if self._seek_debounce_id is not None:
            GLib.source_remove(self._seek_debounce_id)
            self._seek_debounce_id = None
        return False

    def _on_seek_release(self, _scale, _event):
        if not self._seekable:
            self._seeking_drag = False
            return False
        self._seeking_drag = False
        if self._seek_debounce_id is not None:
            GLib.source_remove(self._seek_debounce_id)
            self._seek_debounce_id = None
        self._ignore_seek_poll_until = time.monotonic() + 0.6
        GLib.idle_add(self._commit_seek_from_scale)
        return False

    def _commit_seek_from_scale(self):
        self._commit_seek(self.seek_scale.get_value())
        return False

    def _on_seek_changed(self, scale):
        if self._syncing_seek or not self._seekable or self._duration_sec <= 0:
            return
        val = max(0.0, min(float(scale.get_value()), self._duration_sec))
        pos_txt = format_timestamp(val)
        dur_txt = format_timestamp(self._duration_sec)
        self.pos_lbl.set_text(pos_txt)
        self.seek_scale.set_tooltip_text(f"{pos_txt} / {dur_txt}")
        self._ignore_seek_poll_until = time.monotonic() + 0.6
        if not self._seeking_drag:
            if self._seek_debounce_id is not None:
                GLib.source_remove(self._seek_debounce_id)
            self._seek_debounce_id = GLib.timeout_add(60, self._commit_seek, val)

    def _commit_seek(self, target_sec):
        self._seek_debounce_id = None
        if not self._seekable or self._duration_sec <= 0:
            return False
        clamped = max(0.0, min(float(target_sec), self._duration_sec))
        self._ignore_seek_poll_until = time.monotonic() + 0.6
        run_cmd(self._pctl("position", f"{clamped:.2f}"))
        return False

    def _update_seek_ui(self, has_player, pos_sec, duration_sec):
        seekable = bool(has_player and duration_sec is not None and 0.5 <= duration_sec <= 86400 * 7)
        self._seekable = seekable
        self._duration_sec = duration_sec if seekable else 0.0

        pos_ctx = self.pos_lbl.get_style_context()
        dur_ctx = self.dur_lbl.get_style_context()

        if not seekable:
            self._seeking_drag = False
            pos_ctx.add_class("disabled")
            dur_ctx.add_class("disabled")
            self.seek_scale.set_sensitive(False)
            self._syncing_seek = True
            self.seek_adj.set_upper(100.0)
            self.seek_scale.set_value(0.0)
            self._syncing_seek = False
            if has_player and pos_sec is not None and pos_sec >= 0:
                self.pos_lbl.set_text(format_timestamp(pos_sec))
            else:
                self.pos_lbl.set_text("--:--")
            self.dur_lbl.set_text("--:--")
            self.seek_scale.set_tooltip_text("Seeking unavailable")
            return

        pos_ctx.remove_class("disabled")
        dur_ctx.remove_class("disabled")
        self.seek_scale.set_sensitive(True)
        dur_txt = format_timestamp(duration_sec)
        self.dur_lbl.set_text(dur_txt)

        if self._seeking_drag or time.monotonic() < self._ignore_seek_poll_until:
            return

        clamped_pos = max(0.0, min(float(pos_sec or 0.0), duration_sec))
        pos_txt = format_timestamp(clamped_pos)
        self._syncing_seek = True
        self.seek_adj.set_upper(max(1.0, duration_sec))
        self.seek_scale.set_value(clamped_pos)
        self._syncing_seek = False
        self.pos_lbl.set_text(pos_txt)
        self.seek_scale.set_tooltip_text(f"{pos_txt} / {dur_txt}")

    def _on_volume_changed(self, scale):
        if self._syncing_volume:
            return
        val = int(round(scale.get_value()))
        self._update_vol_labels(val, False, self._vol_source)
        self._ignore_vol_poll_until = time.monotonic() + 0.5
        if self._vol_debounce_id is not None:
            GLib.source_remove(self._vol_debounce_id)
        self._vol_debounce_id = GLib.timeout_add(40, self._commit_volume, val)

    def _commit_volume(self, val):
        self._vol_debounce_id = None
        if self._vol_source == "mpris":
            rc, _ = run_cmd(self._pctl("volume", f"{val / 100.0:.3f}"))
            if rc != 0:
                self._vol_source = "wpctl"
                run_cmd(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "0"])
                run_cmd(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{val}%"])
        else:
            run_cmd(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "0"])
            run_cmd(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{val}%"])
        return False

    def _update_vol_labels(self, pct, muted, source):
        ctx = self.vol_icon.get_style_context()
        if muted or pct == 0:
            self.vol_icon.set_text("󰝟")
            ctx.add_class("muted")
        else:
            ctx.remove_class("muted")
            if pct < 34:
                self.vol_icon.set_text("󰕿")
            elif pct < 67:
                self.vol_icon.set_text("󰖀")
            else:
                self.vol_icon.set_text("󰕾")
        self.vol_pct.set_text("Mute" if muted else f"{pct}%")
        tip = "Player Volume (MPRIS)" if source == "mpris" else "System Volume (PipeWire)"
        self.vol_icon.set_tooltip_text(tip)
        self.vol_scale.set_tooltip_text(f"{tip}: {pct}%")

    def _apply_loop_ui(self, mode, supported):
        self._loop_supported = supported
        self._current_loop = mode if mode in ("None", "Playlist", "Track") else "None"
        ctx = self.loop_btn.get_style_context()
        ctx.remove_class("loop-active")
        ctx.remove_class("loop-track")
        self.loop_btn.set_sensitive(supported)
        if not supported:
            self.loop_btn.set_label("󰑗")
            self.loop_btn.set_tooltip_text("Repeat not supported by player")
            return
        if self._current_loop == "Playlist":
            self.loop_btn.set_label("󰑖")
            ctx.add_class("loop-active")
            self.loop_btn.set_tooltip_text("Repeat: Playlist (click for Track)")
        elif self._current_loop == "Track":
            self.loop_btn.set_label("󰑘")
            ctx.add_class("loop-track")
            self.loop_btn.set_tooltip_text("Repeat: Track (click for Off)")
        else:
            self.loop_btn.set_label("󰑗")
            self.loop_btn.set_tooltip_text("Repeat: Off (click for Playlist)")

    def _load_art(self, art_url):
        if art_url == self._current_art_url:
            return
        self._current_art_url = art_url
        self._art_token += 1
        token = self._art_token

        if not art_url:
            self.art_stack.set_visible_child_name("fallback")
            return

        if art_url.startswith("file://"):
            parsed = urllib.parse.urlsplit(art_url)
            local_path = urllib.parse.unquote(parsed.path)
            if os.path.isfile(local_path):
                try:
                    pix = make_rounded_pixbuf(local_path)
                    self.art_image.set_from_pixbuf(pix)
                    self.art_image.show()
                    self.art_stack.set_visible_child_name("image")
                    return
                except Exception:
                    pass
            self.art_stack.set_visible_child_name("fallback")
            return

        if art_url.startswith(("http://", "https://")):
            os.makedirs(CACHE_DIR, exist_ok=True)
            digest = hashlib.sha256(art_url.encode("utf-8")).hexdigest()[:32]
            cached_png = os.path.join(CACHE_DIR, f"{digest}.png")
            if os.path.isfile(cached_png):
                try:
                    pix = GdkPixbuf.Pixbuf.new_from_file_at_scale(
                        cached_png, ART_SIZE, ART_SIZE, False
                    )
                    self.art_image.set_from_pixbuf(pix)
                    self.art_image.show()
                    self.art_stack.set_visible_child_name("image")
                    return
                except Exception:
                    pass

            def worker():
                tmp_dl = os.path.join(CACHE_DIR, f"{digest}.tmp")
                try:
                    req = urllib.request.Request(
                        art_url,
                        headers={"User-Agent": "waybar-media-popover/1.0"},
                    )
                    with urllib.request.urlopen(req, timeout=8) as resp:
                        data = resp.read()
                    with open(tmp_dl, "wb") as f:
                        f.write(data)
                    with Image.open(tmp_dl) as im:
                        im = im.convert("RGBA")
                        im = ImageOps.fit(
                            im, (ART_SIZE, ART_SIZE), method=Image.Resampling.LANCZOS
                        )
                        mask = Image.new("L", (ART_SIZE, ART_SIZE), 0)
                        draw = ImageDraw.Draw(mask)
                        draw.rounded_rectangle(
                            (0, 0, ART_SIZE - 1, ART_SIZE - 1),
                            radius=ART_RADIUS,
                            fill=255,
                        )
                        alpha = im.getchannel("A")
                        im.putalpha(
                            Image.composite(
                                alpha, Image.new("L", (ART_SIZE, ART_SIZE), 0), mask
                            )
                        )
                        im.save(cached_png, "PNG")
                    try:
                        os.unlink(tmp_dl)
                    except OSError:
                        pass
                    GLib.idle_add(self._set_cached_art, token, cached_png)
                except Exception:
                    try:
                        if os.path.exists(tmp_dl):
                            os.unlink(tmp_dl)
                    except OSError:
                        pass

            threading.Thread(target=worker, daemon=True).start()
            return

        self.art_stack.set_visible_child_name("fallback")

    def _set_cached_art(self, token, cached_png):
        if token != self._art_token:
            return False
        try:
            pix = GdkPixbuf.Pixbuf.new_from_file_at_scale(
                cached_png, ART_SIZE, ART_SIZE, False
            )
            self.art_image.set_from_pixbuf(pix)
            self.art_image.show()
            self.art_stack.set_visible_child_name("image")
        except Exception:
            self.art_stack.set_visible_child_name("fallback")
        return False

    def _read_volume(self, has_player):
        if has_player:
            rc, out = run_cmd(self._pctl("volume"))
            if rc == 0 and out:
                try:
                    val = float(out)
                    if 0.0 <= val <= 1.5:
                        pct = max(0, min(100, int(round(val * 100))))
                        return "mpris", pct, False
                except ValueError:
                    pass
        rc, out = run_cmd(["wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@"])
        if rc == 0 and out:
            m = re.search(r"Volume:\s*([0-9.]+)", out)
            if m:
                pct = max(0, min(100, int(round(float(m.group(1)) * 100))))
                muted = "[MUTED]" in out
                return "wpctl", pct, muted
        return "wpctl", 0, False

    def _read_position_and_length(self, len_raw, pos_raw):
        duration_sec = None
        if len_raw:
            try:
                val_us = float(len_raw.strip())
                if val_us > 0:
                    duration_sec = val_us / 1_000_000.0
            except ValueError:
                pass

        pos_sec = None
        pos_rc, pos_out = run_cmd(self._pctl("position"))
        if pos_rc == 0 and pos_out:
            try:
                val_s = float(pos_out.strip())
                if val_s >= 0:
                    pos_sec = val_s
            except ValueError:
                pass
        if pos_sec is None and pos_raw:
            try:
                val_us = float(pos_raw.strip())
                if val_us >= 0:
                    pos_sec = val_us / 1_000_000.0
            except ValueError:
                pass
        return pos_sec, duration_sec

    def refresh_state(self):
        rc, meta_raw = run_cmd(
            [
                "playerctl",
                "metadata",
                "--format",
                "{{playerInstance}}\t{{playerName}}\t{{status}}\t{{title}}\t{{artist}}\t{{album}}\t{{mpris:artUrl}}\t{{mpris:length}}\t{{position}}",
            ]
        )

        st_ctx = self.status_lbl.get_style_context()
        st_ctx.remove_class("paused")
        st_ctx.remove_class("stopped")

        has_player = rc == 0 and bool(meta_raw)
        if has_player:
            parts = meta_raw.split("\t")
            while len(parts) < 9:
                parts.append("")
            (
                player_inst,
                player,
                status,
                title,
                artist,
                album,
                art_url,
                len_raw,
                pos_raw,
            ) = parts[:9]
            self._active_player = (player_inst or player or "").strip()
            player_label = (player or player_inst or "PLAYER").upper()
            status_upper = (status or "STOPPED").upper()
            self.status_lbl.set_text(f"{player_label} · {status_upper}")
            if status == "Paused":
                st_ctx.add_class("paused")
                self.play_btn.set_label("󰐊")
            elif status == "Playing":
                self.play_btn.set_label("󰏤")
            else:
                st_ctx.add_class("stopped")
                self.play_btn.set_label("󰐊")

            self.title_lbl.set_text(title or "Unknown Track")
            self.artist_lbl.set_text(artist or "Unknown Artist")
            self.album_lbl.set_text(album or "")
            self.album_lbl.set_visible(bool(album))

            for btn in (self.prev_btn, self.play_btn, self.next_btn):
                btn.set_sensitive(True)

            loop_rc, loop_out = run_cmd(self._pctl("loop"))
            if loop_rc == 0 and loop_out in ("None", "Playlist", "Track"):
                self._apply_loop_ui(loop_out, True)
            else:
                self._apply_loop_ui("None", False)

            pos_sec, duration_sec = self._read_position_and_length(len_raw, pos_raw)
            self._update_seek_ui(True, pos_sec, duration_sec)
            self._load_art(art_url)
        else:
            self._active_player = ""
            st_ctx.add_class("stopped")
            self.status_lbl.set_text("NO ACTIVE MEDIA")
            self.title_lbl.set_text("Nothing Playing")
            self.artist_lbl.set_text("Start Spotify or another MPRIS player")
            self.album_lbl.set_visible(False)
            self.play_btn.set_label("󰐊")
            for btn in (self.prev_btn, self.play_btn, self.next_btn):
                btn.set_sensitive(False)
            self._apply_loop_ui("None", False)
            self._update_seek_ui(False, None, None)
            self._load_art("")

        src, pct, muted = self._read_volume(has_player)
        self._vol_source = src
        if time.monotonic() >= self._ignore_vol_poll_until:
            self._syncing_volume = True
            self.vol_scale.set_value(pct)
            self._syncing_volume = False
            self._update_vol_labels(pct, muted, src)

        return True


def main():
    if toggle_existing_instance():
        return 0
    write_pid()
    atexit.register(remove_own_pid)

    win = MediaPopover()
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, win.close_app)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, win.close_app)

    win.start()
    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(main())
