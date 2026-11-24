#!/usr/bin/env python3
"""Auto-switch Hyprland between the 'empty' and default submaps via socket2."""

import atexit
import json
import os
import signal
import socket
import sys
import time

RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
HIS = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
PID_FILE = os.path.join(RUNTIME_DIR, "empty-workspace-submap.pid")

PASSIVE_LAYERS = {
    "hyprpaper",
    "waybar",
    "main-bar",
    "secondary-bar",
    "swayosd",
    "notifications",
    "mako",
    "selection",
}

GLOBAL_BLOCKING_LAYERS = {
    "rofi",
    "launcher",
    "hyprlock",
    "logout_dialog",
    "wlogout",
}

TRIGGER_EVENTS = {
    "workspace",
    "workspacev2",
    "focusedmon",
    "focusedmonv2",
    "activewindow",
    "activewindowv2",
    "openwindow",
    "closewindow",
    "movewindow",
    "movewindowv2",
    "activespecial",
    "activespecialv2",
    "openlayer",
    "closelayer",
    "configreloaded",
}

running = True


def resolve_sockets():
    his = HIS
    if not his:
        hypr_dir = os.path.join(RUNTIME_DIR, "hypr")
        if os.path.isdir(hypr_dir):
            entries = sorted(
                (
                    os.path.join(hypr_dir, name)
                    for name in os.listdir(hypr_dir)
                    if os.path.isdir(os.path.join(hypr_dir, name))
                ),
                key=os.path.getmtime,
                reverse=True,
            )
            if entries:
                his = os.path.basename(entries[0])
    if not his:
        return None, None
    base = os.path.join(RUNTIME_DIR, "hypr", his)
    return os.path.join(base, ".socket.sock"), os.path.join(base, ".socket2.sock")


def is_our_pid(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            cmd = f.read().replace(b"\x00", b" ").decode("utf-8", errors="ignore")
        return "empty-workspace-submap.py" in cmd
    except OSError:
        return False


def replace_previous_instance():
    if not os.path.exists(PID_FILE):
        return
    try:
        with open(PID_FILE, encoding="utf-8") as f:
            old_pid = int(f.read().strip())
    except (OSError, ValueError):
        return
    if old_pid != os.getpid() and is_our_pid(old_pid):
        try:
            os.kill(old_pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        for _ in range(15):
            if not is_our_pid(old_pid):
                break
            time.sleep(0.02)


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


def hypr_req(sock_path, payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(1.5)
        s.connect(sock_path)
        s.sendall(payload.encode("utf-8"))
        chunks = []
        while True:
            data = s.recv(65536)
            if not data:
                break
            chunks.append(data)
    return b"".join(chunks).decode("utf-8", errors="replace")


def hypr_json(sock_path, query):
    raw = hypr_req(sock_path, query)
    return json.loads(raw) if raw.strip() else {}


def workspace_is_truly_empty(sock_path):
    try:
        monitors = hypr_json(sock_path, "j/monitors")
        if not isinstance(monitors, list):
            return False

        focused_mon = None
        for mon in monitors:
            if mon.get("focused"):
                focused_mon = mon
                break
        if focused_mon is None:
            return False

        sw = focused_mon.get("specialWorkspace") or {}
        if sw.get("name") or sw.get("address") or int(sw.get("id") or 0) != 0:
            return False

        focused_mon_name = focused_mon.get("name") or ""
        aw = hypr_json(sock_path, "j/activeworkspace")
        if int(aw.get("windows", 1)) != 0:
            return False
        if aw.get("monitor") and focused_mon_name and aw.get("monitor") != focused_mon_name:
            return False

        win = hypr_json(sock_path, "j/activewindow")
        addr = str(win.get("address") or "").strip() if isinstance(win, dict) else ""
        if addr and addr != "0x0":
            return False

        layers = hypr_json(sock_path, "j/layers")
        if isinstance(layers, dict):
            for mon_name, mon_data in layers.items():
                levels = mon_data.get("levels") or {}
                for lvl, items in levels.items():
                    if lvl == "0" or not isinstance(items, list):
                        continue
                    for layer in items:
                        ns = (layer.get("namespace") or "").strip().lower()
                        if not ns:
                            continue
                        if ns in GLOBAL_BLOCKING_LAYERS or ns.startswith("rofi"):
                            return False
                        if mon_name == focused_mon_name and ns not in PASSIVE_LAYERS:
                            return False
        return True
    except Exception:
        return False


def current_submap(sock_path):
    try:
        res = hypr_json(sock_path, "j/submap")
        return res if isinstance(res, str) else ""
    except Exception:
        return ""


def sync_submap(sock_path):
    want_empty = workspace_is_truly_empty(sock_path)
    actual = current_submap(sock_path)
    if want_empty and actual != "empty":
        try:
            hypr_req(sock_path, 'dispatch hl.dsp.submap("empty")')
        except Exception:
            pass
    elif not want_empty and actual == "empty":
        try:
            hypr_req(sock_path, 'dispatch hl.dsp.submap("reset")')
        except Exception:
            pass


def handle_signal(_signum, _frame):
    global running
    running = False


def main():
    global running
    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    replace_previous_instance()
    write_pid()
    atexit.register(remove_own_pid)

    sock_path, sock2_path = resolve_sockets()
    if not sock_path or not sock2_path or not os.path.exists(sock_path):
        return 1

    sync_submap(sock_path)

    while running:
        if not os.path.exists(sock2_path):
            break
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s2:
                s2.settimeout(2.0)
                s2.connect(sock2_path)
                buf = ""
                while running:
                    try:
                        chunk = s2.recv(4096)
                    except socket.timeout:
                        continue
                    if not chunk:
                        break
                    buf += chunk.decode("utf-8", errors="replace")
                    needs_sync = False
                    while "\n" in buf:
                        line, buf = buf.split("\n", 1)
                        line = line.strip()
                        if ">>" not in line:
                            continue
                        ev, _data = line.split(">>", 1)
                        if ev == "submap":
                            continue
                        if ev in TRIGGER_EVENTS:
                            needs_sync = True
                    if needs_sync:
                        sync_submap(sock_path)
        except OSError:
            if not os.path.exists(sock2_path):
                break
            time.sleep(0.25)

    return 0


if __name__ == "__main__":
    sys.exit(main())
