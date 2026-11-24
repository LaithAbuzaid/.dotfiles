#!/usr/bin/env python3
"""Noir Obsidian & Blood Crimson Universal Audio Popover for Waybar."""

import ctypes

# Load libgtk-layer-shell before GTK/GI so Wayland layer-shell symbols resolve first.
ctypes.CDLL("libgtk-layer-shell.so")

import atexit
import json
import os
import re
import signal
import subprocess
import sys
import time

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("GLibUnix", "2.0")
gi.require_version("GtkLayerShell", "0.1")
gi.require_version("Pango", "1.0")

from gi.repository import Gdk, GLib, GLibUnix, Gtk, GtkLayerShell, Pango

RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
PID_FILE = os.path.join(RUNTIME_DIR, "audio-popover.pid")
THEME_COLORS_CSS = os.path.expanduser(
    "~/.config/hypr/themes/current/popover-colors.css"
)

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

#header-title {
    color: @accent_hover;
    font-size: 10px;
    font-weight: 700;
    letter-spacing: 0.8px;
}

#section-title {
    color: @text_muted;
    font-size: 9px;
    font-weight: 700;
    letter-spacing: 0.7px;
}

#divider {
    background-color: @bg_overlay;
    min-height: 1px;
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

#vol-pct {
    color: @text_primary;
    font-size: 11px;
    font-weight: 600;
    min-width: 36px;
}

#vol-pct.muted {
    color: @accent_bright;
}

scale#master-scale trough {
    background-color: @bg_base;
    border: 1px solid @border_inactive;
    border-radius: 4px;
    min-height: 7px;
}

scale#master-scale highlight {
    background-color: @accent_primary;
    border-radius: 4px;
    min-height: 7px;
}

scale#master-scale.muted highlight {
    background-color: @text_muted;
}

scale#master-scale slider {
    background-color: @text_primary;
    border: 2px solid @accent_primary;
    border-radius: 99px;
    min-width: 15px;
    min-height: 15px;
    margin: -5px 0;
    box-shadow: none;
}

scale#master-scale slider:hover {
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
"""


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
        return "audio-popover.py" in cmd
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


def parse_wpctl_volume(target):
    rc, out = run_cmd(["wpctl", "get-volume", target])
    if rc != 0 or not out:
        return 0, False
    m = re.search(r"Volume:\s*([0-9.]+)", out)
    pct = max(0, min(100, int(round(float(m.group(1)) * 100)))) if m else 0
    muted = "[MUTED]" in out
    return pct, muted


def sink_icon(sink_name, desc, port_name="", port_desc="", props=None):
    props = props or {}
    hay = " ".join(
        [
            sink_name or "",
            desc or "",
            port_name or "",
            port_desc or "",
            props.get("device.bus", ""),
            props.get("device.form_factor", ""),
        ]
    ).lower()
    if "bluez" in hay or "bluetooth" in hay:
        return "󰂯"
    if "headphone" in hay or "headset" in hay:
        return "󰋋"
    if "hdmi" in hay or "displayport" in hay:
        return "󰡁"
    return "󰓃"


def clean_sink_label(desc, port_desc=""):
    short_desc = re.sub(r"\s+(Analog Stereo|Digital Stereo.*|Pro Audio)$", "", desc or "").strip()
    short_desc = short_desc or (desc or "Audio Output")
    if port_desc and port_desc.lower() not in short_desc.lower():
        return f"{port_desc} · {short_desc}"
    return short_desc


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


def _sink_sort_key(entry):
    hay = " ".join(
        [
            entry.get("sink_name", ""),
            entry.get("port_name", ""),
            entry.get("label", ""),
        ]
    ).lower()
    if any(k in hay for k in ("headphone", "headset", "bluez", "bluetooth", "usb")):
        tier = 0
    elif "hdmi" in hay or "displayport" in hay:
        tier = 3
    elif any(k in hay for k in ("analog", "lineout", "line out", "speaker", "built-in", "alc")):
        tier = 1
    else:
        tier = 2
    return (tier, 0 if entry.get("active") else 1)


def list_output_devices():
    """Return list of dicts describing selectable PipeWire output devices/ports."""
    rc_def, default_sink = run_cmd(["pactl", "get-default-sink"])
    if rc_def != 0:
        default_sink = ""

    rc_sinks, sinks_raw = run_cmd(["pactl", "-f", "json", "list", "sinks"])
    entries = []
    if rc_sinks == 0 and sinks_raw:
        try:
            sinks = json.loads(sinks_raw)
            for s in sinks:
                sname = s.get("name", "")
                sidx = str(s.get("index", ""))
                sdesc = s.get("description") or sname
                active_port = s.get("active_port") or ""
                props = s.get("properties") or {}
                ports = s.get("ports") or []
                avail_ports = [p for p in ports if p.get("availability") != "not available"]

                if len(avail_ports) > 1:
                    for p in avail_ports:
                        pname = p.get("name", "")
                        pdesc = p.get("description") or pname
                        is_active = (sname == default_sink) and (pname == active_port)
                        entries.append(
                            {
                                "key": f"{sname}::{pname}",
                                "sink_name": sname,
                                "sink_index": sidx,
                                "port_name": pname,
                                "label": clean_sink_label(sdesc, pdesc),
                                "icon": sink_icon(sname, sdesc, pname, pdesc, props),
                                "active": is_active,
                            }
                        )
                else:
                    p = avail_ports[0] if avail_ports else None
                    pname = (p.get("name") if p else active_port) or ""
                    pdesc = (p.get("description") if p else "") or ""
                    entries.append(
                        {
                            "key": f"{sname}::{pname}",
                            "sink_name": sname,
                            "sink_index": sidx,
                            "port_name": pname if p else "",
                            "label": clean_sink_label(sdesc, pdesc),
                            "icon": sink_icon(sname, sdesc, pname, pdesc, props),
                            "active": (sname == default_sink),
                        }
                    )
            entries.sort(key=_sink_sort_key)
            return entries
        except Exception:
            pass

    # Fallback via wpctl status if pactl JSON is unavailable
    rc_wp, wp_out = run_cmd(["wpctl", "status"])
    if rc_wp == 0 and wp_out:
        in_audio = False
        in_sinks = False
        for line in wp_out.splitlines():
            stripped = line.strip()
            if stripped == "Audio":
                in_audio = True
                continue
            if in_audio and stripped in ("Video", "Settings"):
                break
            if in_audio and "├─ Sinks:" in line or "└─ Sinks:" in line:
                in_sinks = True
                continue
            if in_sinks:
                if "Sources:" in line or "Filters:" in line or "Streams:" in line:
                    break
                m = re.search(r"(\*?)\s+(\d+)\.\s+([^\[]+)", line)
                if m:
                    is_active = m.group(1) == "*"
                    sidx = m.group(2)
                    label = m.group(3).strip()
                    entries.append(
                        {
                            "key": f"wpctl::{sidx}",
                            "sink_name": "",
                            "sink_index": sidx,
                            "port_name": "",
                            "label": label,
                            "icon": sink_icon("", label),
                            "active": is_active,
                        }
                    )
    entries.sort(key=_sink_sort_key)
    return entries


class AudioPopover(Gtk.Window):
    def __init__(self):
        super().__init__(type=Gtk.WindowType.TOPLEVEL)
        self.set_title("Audio Controls")
        self.set_decorated(False)
        self.set_app_paintable(True)
        screen = self.get_screen()
        visual = screen.get_rgba_visual()
        if visual is not None:
            self.set_visual(visual)

        GtkLayerShell.init_for_window(self)
        GtkLayerShell.set_namespace(self, "audio-popover")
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

        self._syncing_volume = False
        self._vol_debounce_id = None
        self._ignore_vol_poll_until = 0.0
        self._sink_muted = False
        self._last_sinks_sig = None
        self._poll_id = None

        self._build_ui()

        self.connect("key-press-event", self._on_key_press)
        self.connect("destroy", self._on_destroy)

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
        align_box.set_halign(Gtk.Align.END)
        align_box.set_valign(Gtk.Align.START)
        align_box.set_margin_top(6)
        align_box.set_margin_end(210)
        backdrop.add(align_box)

        card_event = Gtk.EventBox()
        card_event.set_visible_window(True)
        card_event.connect("button-press-event", lambda _w, _e: True)
        align_box.add(card_event)

        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        card.set_name("popover-card")
        card.set_size_request(332, -1)
        card_event.add(card)

        # Header row: AUDIO title + Mic mute toggle + pavucontrol shortcut
        hdr_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        card.pack_start(hdr_row, False, False, 0)

        hdr_lbl = Gtk.Label(label="AUDIO")
        hdr_lbl.set_name("header-title")
        hdr_lbl.set_xalign(0.0)
        hdr_row.pack_start(hdr_lbl, True, True, 0)

        self.mic_btn = Gtk.Button(label="󰍬 Mic")
        self.mic_btn.get_style_context().add_class("hdr-btn")
        self.mic_btn.set_tooltip_text("Toggle Default Microphone Mute")
        self.mic_btn.connect("clicked", self._on_mic_toggle)
        hdr_row.pack_start(self.mic_btn, False, False, 0)

        mixer_btn = Gtk.Button(label="󰒓")
        mixer_btn.get_style_context().add_class("hdr-btn")
        mixer_btn.get_style_context().add_class("mixer-btn")
        mixer_btn.set_tooltip_text("Open Full Mixer (pavucontrol)")
        mixer_btn.connect("clicked", self._on_open_mixer)
        hdr_row.pack_start(mixer_btn, False, False, 0)

        # Master Output slider row
        vol_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        card.pack_start(vol_row, False, False, 0)

        self.mute_btn = Gtk.Button(label="󰕾")
        self.mute_btn.get_style_context().add_class("mute-btn")
        self.mute_btn.set_tooltip_text("Toggle Output Mute")
        self.mute_btn.connect("clicked", self._on_sink_mute_toggle)
        vol_row.pack_start(self.mute_btn, False, False, 0)

        adj = Gtk.Adjustment(value=50, lower=0, upper=100, step_increment=2, page_increment=5)
        self.vol_scale = Gtk.Scale(orientation=Gtk.Orientation.HORIZONTAL, adjustment=adj)
        self.vol_scale.set_name("master-scale")
        self.vol_scale.set_draw_value(False)
        self.vol_scale.set_hexpand(True)
        self.vol_scale.connect("value-changed", self._on_volume_changed)
        vol_row.pack_start(self.vol_scale, True, True, 0)

        self.vol_pct = Gtk.Label(label="50%")
        self.vol_pct.set_name("vol-pct")
        self.vol_pct.set_xalign(1.0)
        vol_row.pack_start(self.vol_pct, False, False, 0)

        divider = Gtk.Box()
        divider.set_name("divider")
        card.pack_start(divider, False, False, 0)

        sec_lbl = Gtk.Label(label="OUTPUT DEVICE")
        sec_lbl.set_name("section-title")
        sec_lbl.set_xalign(0.0)
        card.pack_start(sec_lbl, False, False, 0)

        self.sinks_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        card.pack_start(self.sinks_box, False, False, 0)

    def _on_backdrop_click(self, _widget, _event):
        self.close_app()
        return True

    def _on_key_press(self, _widget, event):
        if event.keyval == Gdk.KEY_Escape:
            self.close_app()
            return True
        return False

    def _on_destroy(self, *_args):
        if self._poll_id is not None:
            GLib.source_remove(self._poll_id)
            self._poll_id = None
        if self._vol_debounce_id is not None:
            GLib.source_remove(self._vol_debounce_id)
            self._vol_debounce_id = None
        remove_own_pid()
        if Gtk.main_level() > 0:
            Gtk.main_quit()

    def close_app(self):
        remove_own_pid()
        self.destroy()
        return False

    def _on_open_mixer(self, _btn):
        try:
            subprocess.Popen(
                ["pavucontrol"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except Exception:
            pass
        self.close_app()

    def _on_mic_toggle(self, _btn):
        run_cmd(["wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle"])
        self._refresh_mic()

    def _on_sink_mute_toggle(self, _btn):
        run_cmd(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
        self._ignore_vol_poll_until = 0.0
        self._refresh_master_volume()

    def _on_volume_changed(self, scale):
        if self._syncing_volume:
            return
        val = int(round(scale.get_value()))
        self._sink_muted = False
        self._update_master_labels(val, False)
        self._ignore_vol_poll_until = time.monotonic() + 0.45
        if self._vol_debounce_id is not None:
            GLib.source_remove(self._vol_debounce_id)
        self._vol_debounce_id = GLib.timeout_add(35, self._commit_volume, val)

    def _commit_volume(self, val):
        self._vol_debounce_id = None
        run_cmd(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "0"])
        run_cmd(["wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", f"{val}%"])
        return False

    def _update_master_labels(self, pct, muted):
        mute_ctx = self.mute_btn.get_style_context()
        pct_ctx = self.vol_pct.get_style_context()
        scale_ctx = self.vol_scale.get_style_context()
        if muted:
            self.mute_btn.set_label("󰝟")
            mute_ctx.add_class("muted")
            pct_ctx.add_class("muted")
            scale_ctx.add_class("muted")
            self.vol_pct.set_text("Mute")
        else:
            mute_ctx.remove_class("muted")
            pct_ctx.remove_class("muted")
            scale_ctx.remove_class("muted")
            if pct == 0:
                self.mute_btn.set_label("󰝟")
            elif pct < 34:
                self.mute_btn.set_label("󰕿")
            elif pct < 67:
                self.mute_btn.set_label("󰖀")
            else:
                self.mute_btn.set_label("󰕾")
            self.vol_pct.set_text(f"{pct}%")

    def _refresh_master_volume(self):
        pct, muted = parse_wpctl_volume("@DEFAULT_AUDIO_SINK@")
        self._sink_muted = muted
        if time.monotonic() >= self._ignore_vol_poll_until:
            self._syncing_volume = True
            self.vol_scale.set_value(pct)
            self._syncing_volume = False
            self._update_master_labels(pct, muted)

    def _refresh_mic(self):
        pct, muted = parse_wpctl_volume("@DEFAULT_AUDIO_SOURCE@")
        ctx = self.mic_btn.get_style_context()
        if muted:
            ctx.add_class("mic-muted")
            self.mic_btn.set_label("󰍭 Muted")
            self.mic_btn.set_tooltip_text("Microphone Muted (click to unmute)")
        else:
            ctx.remove_class("mic-muted")
            self.mic_btn.set_label("󰍬 Mic")
            self.mic_btn.set_tooltip_text(f"Microphone Active ({pct}%) — click to mute")

    def _on_select_sink(self, _btn, entry):
        sname = entry["sink_name"]
        sidx = entry["sink_index"]
        pname = entry["port_name"]
        if sname:
            run_cmd(["pactl", "set-default-sink", sname])
            if pname:
                run_cmd(["pactl", "set-sink-port", sname, pname])
            rc, inputs_out = run_cmd(["pactl", "list", "short", "sink-inputs"])
            if rc == 0 and inputs_out:
                for line in inputs_out.splitlines():
                    parts = line.split()
                    if parts and parts[0].isdigit():
                        run_cmd(["pactl", "move-sink-input", parts[0], sname])
        if sidx and sidx.isdigit():
            run_cmd(["wpctl", "set-default", sidx])
        self._ignore_vol_poll_until = 0.0
        self.refresh_state()

    def _rebuild_sinks(self):
        entries = list_output_devices()
        sig = tuple((e["key"], e["label"], e["active"]) for e in entries)
        if sig == self._last_sinks_sig:
            return
        self._last_sinks_sig = sig

        for child in self.sinks_box.get_children():
            self.sinks_box.remove(child)

        if not entries:
            lbl = Gtk.Label(label="No audio outputs found")
            lbl.set_name("empty-label")
            lbl.set_xalign(0.0)
            self.sinks_box.pack_start(lbl, False, False, 0)
            self.sinks_box.show_all()
            return

        for entry in entries:
            btn = Gtk.Button()
            btn.get_style_context().add_class("sink-btn")
            if entry["active"]:
                btn.get_style_context().add_class("active")

            row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            icon_lbl = Gtk.Label(label=entry["icon"])
            icon_lbl.set_name("sink-icon")
            row.pack_start(icon_lbl, False, False, 0)

            name_lbl = Gtk.Label(label=entry["label"])
            name_lbl.set_xalign(0.0)
            name_lbl.set_ellipsize(Pango.EllipsizeMode.END)
            name_lbl.set_max_width_chars(28)
            row.pack_start(name_lbl, True, True, 0)

            if entry["active"]:
                dot_lbl = Gtk.Label(label="●")
                dot_lbl.set_name("sink-dot")
                row.pack_start(dot_lbl, False, False, 0)

            btn.add(row)
            btn.set_tooltip_text(entry["label"])
            btn.connect("clicked", self._on_select_sink, entry)
            self.sinks_box.pack_start(btn, False, False, 0)

        self.sinks_box.show_all()

    def refresh_state(self):
        self._refresh_master_volume()
        self._refresh_mic()
        self._rebuild_sinks()
        return True


def main():
    if toggle_existing_instance():
        return 0
    write_pid()
    atexit.register(remove_own_pid)

    win = AudioPopover()
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, win.close_app)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, win.close_app)

    win.start()
    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(main())
