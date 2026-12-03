#!/usr/bin/env python3
"""Clear MPD queue, load SELECTED_SONGS in a true random order, and play track #1."""

from __future__ import annotations

import json
import os
import random
import socket
import subprocess

MPD_HOST = os.environ.get("MPD_HOST", "127.0.0.1")
MPD_PORT = int(os.environ.get("MPD_PORT", "6600"))
MPD_TIMEOUT = 2.0
CHUNK_SIZE = 1000
WAYBAR_MEDIA_SIGNAL = 11
ALLOWED_TABS = {"playlists", "directories"}


def mpd_escape(arg: str) -> str:
    """Quote an argument safely for MPD's TCP protocol."""
    return '"' + arg.replace("\\", "\\\\").replace('"', '\\"') + '"'


def mpd_send_list(commands: list[str]) -> bool:
    """Execute a command list on MPD over localhost TCP."""
    if not commands:
        return True
    try:
        with socket.create_connection((MPD_HOST, MPD_PORT), timeout=MPD_TIMEOUT) as sock:
            sock.settimeout(MPD_TIMEOUT)
            fh = sock.makefile("rw", encoding="utf-8", errors="replace", newline="\n")
            banner = fh.readline()
            if not banner.startswith("OK MPD"):
                return False
            fh.write("command_list_begin\n")
            for cmd in commands:
                fh.write(cmd + "\n")
            fh.write("command_list_end\n")
            fh.flush()
            while True:
                line = fh.readline()
                if not line:
                    return False
                stripped = line.rstrip("\r\n")
                if stripped == "OK":
                    return True
                if stripped.startswith("ACK "):
                    return False
    except OSError:
        return False


def get_active_tab(pid: str) -> str:
    """Query rmpc's active tab name via IPC; return empty string on error."""
    if not pid:
        return ""
    try:
        res = subprocess.run(
            ["rmpc", "remote", "--pid", pid, "query", "activetab"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=0.5,
            check=False,
        )
        if res.returncode != 0:
            return ""
        raw = res.stdout.strip()
        if not raw:
            return ""
        if raw.startswith("{"):
            data = json.loads(raw)
            if isinstance(data, dict):
                return str(data.get("activetab") or data.get("active_tab") or "").strip()
        return raw.strip('" ')
    except Exception:
        return ""


def notify_rmpc(pid: str, message: str) -> None:
    if not pid:
        return
    try:
        subprocess.Popen(
            ["rmpc", "remote", "--pid", pid, "status", "--level", "info", "--timeout", "3000", message],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def notify_waybar() -> None:
    try:
        subprocess.Popen(
            ["pkill", f"-RTMIN+{WAYBAR_MEDIA_SIGNAL}", "-x", "waybar"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def main() -> int:
    pid = os.environ.get("PID", "").strip()
    active_tab = get_active_tab(pid)
    if active_tab and active_tab.casefold() not in ALLOWED_TABS:
        return 0

    raw_songs = os.environ.get("SELECTED_SONGS", "")
    tracks = [line for line in raw_songs.splitlines() if line.strip()]
    if not tracks:
        return 0

    orig_first = tracks[0]
    rng = random.SystemRandom()
    shuffled = list(tracks)
    rng.shuffle(shuffled)
    if len(shuffled) > 1 and shuffled[0] == orig_first:
        swap_idx = rng.randrange(1, len(shuffled))
        shuffled[0], shuffled[swap_idx] = shuffled[swap_idx], shuffled[0]

    total = len(shuffled)
    for start in range(0, total, CHUNK_SIZE):
        chunk = shuffled[start : start + CHUNK_SIZE]
        cmds: list[str] = []
        if start == 0:
            cmds.extend(["clear", "random 0"])
        cmds.extend(f"add {mpd_escape(uri)}" for uri in chunk)
        if start + CHUNK_SIZE >= total:
            cmds.append("play 0")
        if not mpd_send_list(cmds):
            return 1

    notify_waybar()
    msg = f"Shuffled & playing {total} tracks" if total > 1 else "Playing track"
    notify_rmpc(pid, msg)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
