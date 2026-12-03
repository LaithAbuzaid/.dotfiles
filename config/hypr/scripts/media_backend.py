#!/usr/bin/env python3
"""Shared MPD-first + MPRIS media backend for Waybar and media-popover."""

from __future__ import annotations

import fcntl
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

MPD_HOST = os.environ.get("MPD_HOST", "127.0.0.1")
MPD_PORT = int(os.environ.get("MPD_PORT", "6600"))
MPD_TIMEOUT = 1.5


def _read_mpd_conf_path(key: str) -> Path | None:
    xdg_cfg = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    conf_path = xdg_cfg / "mpd/mpd.conf"
    if not conf_path.is_file():
        return None
    try:
        text = conf_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    m = re.search(rf'^\s*{re.escape(key)}\s+"([^"]+)"', text, re.MULTILINE)
    if not m:
        return None
    return Path(os.path.expandvars(m.group(1).strip())).expanduser()


def _resolve_music_dir() -> Path:
    env_dir = os.environ.get("MPD_MUSIC_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    conf_dir = _read_mpd_conf_path("music_directory")
    if conf_dir is not None:
        return conf_dir
    desktop_default = Path.home() / "Games_HDD1/MainMusicFolder/Music"
    if desktop_default.is_dir():
        return desktop_default
    return Path.home() / "Music"


def _resolve_playlist_dir() -> Path:
    env_dir = os.environ.get("MPD_PLAYLIST_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    conf_dir = _read_mpd_conf_path("playlist_directory")
    if conf_dir is not None:
        return conf_dir
    xdg_data = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local/share"))
    share_dir = xdg_data / "mpd/playlists"
    if share_dir.is_dir():
        return share_dir
    xdg_cfg = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return xdg_cfg / "mpd/playlists"


MUSIC_DIR = _resolve_music_dir()
PLAYLIST_DIR = _resolve_playlist_dir()
SWITCHER_PLAYLISTS = (("Mix", "MixOfAll"), ("Headrape", "Headrape"), ("Calm", "Calm"))
RUNTIME_DIR = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp")
ACTIVE_PLAYLIST_STATE_FILE = RUNTIME_DIR / "mpd-active-playlist.json"
SWITCH_LOCK_FILE = Path("/tmp/mpd-switch-playlist.lock")
WAYBAR_MEDIA_SIGNAL = 11
COVER_STEMS = {"cover", "folder", "front"}
COVER_EXTS = {".jpg", ".jpeg", ".png", ".webp"}


def run_cmd(args: list[str], timeout: float = 1.5) -> tuple[int, str]:
    """Run a subprocess quietly and return (returncode, stripped_stdout)."""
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


def notify_waybar() -> None:
    """Ask Waybar to refresh custom/media immediately via SIGRTMIN+11."""
    subprocess.Popen(
        ["pkill", f"-RTMIN+{WAYBAR_MEDIA_SIGNAL}", "-x", "waybar"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def mpd_escape(arg: Any) -> str:
    """Quote an argument safely for MPD's line-based TCP protocol."""
    s = str(arg).replace("\\", "\\\\").replace('"', '\\"')
    return f'"{s}"'


def mpd_command_lines(*commands: str) -> tuple[bool, list[str]]:
    """Execute MPD protocol commands in one TCP round-trip and return raw lines."""
    if not commands:
        return True, []
    try:
        with socket.create_connection((MPD_HOST, MPD_PORT), timeout=MPD_TIMEOUT) as sock:
            sock.settimeout(MPD_TIMEOUT)
            fh = sock.makefile("rw", encoding="utf-8", errors="replace", newline="\n")
            banner = fh.readline()
            if not banner.startswith("OK MPD"):
                return False, []

            if len(commands) == 1:
                fh.write(commands[0] + "\n")
            else:
                fh.write("command_list_begin\n")
                for cmd in commands:
                    fh.write(cmd + "\n")
                fh.write("command_list_end\n")
            fh.flush()

            lines: list[str] = []
            while True:
                line = fh.readline()
                if not line:
                    return False, lines
                stripped = line.rstrip("\r\n")
                if stripped == "OK":
                    return True, lines
                if stripped.startswith("ACK "):
                    return False, lines
                lines.append(stripped)
    except OSError:
        return False, []


def mpd_command(*commands: str) -> tuple[bool, dict[str, str]]:
    """Execute one or more MPD protocol commands in a single TCP round-trip."""
    ok, lines = mpd_command_lines(*commands)
    data: dict[str, str] = {}
    for stripped in lines:
        if ":" in stripped:
            k, v = stripped.split(":", 1)
            key = k.strip()
            val = v.lstrip()
            if key not in data:
                data[key] = val
    return ok, data


def _read_active_playlist_state() -> tuple[str, int | None]:
    try:
        data = json.loads(ACTIVE_PLAYLIST_STATE_FILE.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            pl = str(data.get("playlist") or "")
            qv = data.get("queue_ver")
            return pl, int(qv) if isinstance(qv, int) else None
    except Exception:
        pass
    return "", None


def _write_active_playlist_state(playlist_name: str, queue_ver: int | None) -> None:
    try:
        ACTIVE_PLAYLIST_STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps(
            {"playlist": playlist_name, "queue_ver": queue_ver}, ensure_ascii=False
        )
        fd, tmp_name = tempfile.mkstemp(
            prefix=".mpd-active-pl.", suffix=".tmp", dir=str(ACTIVE_PLAYLIST_STATE_FILE.parent)
        )
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(payload)
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, ACTIVE_PLAYLIST_STATE_FILE)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
    except OSError:
        pass


def _read_m3u_set(playlist_name: str) -> list[str] | None:
    path = PLAYLIST_DIR / f"{playlist_name}.m3u"
    if not path.is_file():
        return None
    try:
        return [
            ln.strip()
            for ln in path.read_text(encoding="utf-8", errors="replace").splitlines()
            if ln.strip() and not ln.lstrip().startswith("#")
        ]
    except OSError:
        return None


def detect_active_mpd_playlist(queue_ver: int | None, queue_len: int | None) -> str:
    """Return active switcher playlist name, syncing gracefully on external changes."""
    cached_pl, cached_ver = _read_active_playlist_state()
    if queue_ver is not None and cached_ver == queue_ver:
        return cached_pl

    detected = ""
    if queue_len is not None and queue_len > 0:
        candidates: list[tuple[str, set[str]]] = []
        for _, pl_name in SWITCHER_PLAYLISTS:
            items = _read_m3u_set(pl_name)
            if items is not None and len(items) == queue_len:
                candidates.append((pl_name, set(items)))
        if candidates:
            ok, q_lines = mpd_command_lines("playlist")
            if ok:
                q_uris = {
                    ln.split(":file:", 1)[1].strip()
                    for ln in q_lines
                    if ":file:" in ln
                }
                for pl_name, item_set in candidates:
                    if q_uris == item_set:
                        detected = pl_name
                        break

    if queue_ver is not None:
        _write_active_playlist_state(detected, queue_ver)
    return detected


def mpd_playlist_exists_nonempty(playlist_name: str) -> bool:
    """Verify the target playlist exists in MPD and contains at least one track."""
    ok, lines = mpd_command_lines("listplaylists")
    if not ok:
        return False
    found = any(
        ln.startswith("playlist:") and ln.split(":", 1)[1].strip() == playlist_name
        for ln in lines
    )
    if not found:
        return False
    ok_items, item_lines = mpd_command_lines(f"listplaylist {mpd_escape(playlist_name)}")
    if not ok_items:
        return False
    return any(ln.startswith("file:") and ln.split(":", 1)[1].strip() for ln in item_lines)


def switch_playlist(playlist_name: str) -> bool:
    """Atomically clear MPD queue, load playlist, shuffle, and play track #1."""
    if not playlist_name:
        return False
    try:
        with SWITCH_LOCK_FILE.open("w", encoding="utf-8") as lock_fh:
            try:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return False

            if not mpd_playlist_exists_nonempty(playlist_name):
                return False

            ok, _ = mpd_command_lines(
                "clear",
                f"load {mpd_escape(playlist_name)}",
                "random 0",
                "shuffle",
                "play 0",
            )
            if not ok:
                return False

            ok_st, st_data = mpd_command("status")
            new_ver = None
            if ok_st and "playlist" in st_data:
                try:
                    new_ver = int(st_data["playlist"])
                except ValueError:
                    pass
            _write_active_playlist_state(playlist_name, new_ver)
            notify_waybar()
            return True
    except OSError:
        return False


def _safe_float(raw: str | None) -> float | None:
    if not raw:
        return None
    try:
        return float(raw.strip())
    except ValueError:
        return None


def get_mpd_media() -> dict[str, Any] | None:
    """Query MPD status and currentsong; return unified dict or None if stopped/empty."""
    ok, data = mpd_command("status", "currentsong")
    if not ok or not data:
        return None

    raw_state = data.get("state", "").lower()
    if raw_state == "play":
        status = "Playing"
    elif raw_state == "pause":
        status = "Paused"
    else:
        return None

    rel_file = data.get("file", "").strip()
    raw_title = data.get("Title", "").strip()
    if not rel_file and not raw_title:
        return None

    title = raw_title or (Path(rel_file).stem if rel_file else "Unknown Track")
    artist = (data.get("Artist") or data.get("AlbumArtist") or "").strip()
    album = data.get("Album", "").strip()

    elapsed = _safe_float(data.get("elapsed"))
    duration = _safe_float(data.get("duration") or data.get("Time"))
    if (elapsed is None or duration is None) and "time" in data and ":" in data["time"]:
        t_el, t_dur = data["time"].split(":", 1)
        if elapsed is None:
            elapsed = _safe_float(t_el)
        if duration is None:
            duration = _safe_float(t_dur)

    vol_pct: int | None = None
    if "volume" in data:
        try:
            v = int(data["volume"])
            if 0 <= v <= 100:
                vol_pct = v
        except ValueError:
            pass

    repeat_on = data.get("repeat") == "1"
    single_on = data.get("single") == "1"
    if repeat_on and single_on:
        loop_mode = "Track"
    elif repeat_on:
        loop_mode = "Playlist"
    else:
        loop_mode = "None"

    random_on = data.get("random") == "1"

    queue_ver: int | None = None
    if "playlist" in data:
        try:
            queue_ver = int(data["playlist"])
        except ValueError:
            pass
    queue_len: int | None = None
    if "playlistlength" in data:
        try:
            queue_len = int(data["playlistlength"])
        except ValueError:
            pass
    active_playlist = detect_active_mpd_playlist(queue_ver, queue_len)

    return {
        "backend": "mpd",
        "player_instance": "mpd",
        "player_name": "mpd",
        "source_label": "MPD",
        "status": status,
        "title": title,
        "artist": artist,
        "album": album,
        "file": rel_file,
        "art_url": f"mpd://{rel_file}" if rel_file else "",
        "pos_sec": elapsed,
        "duration_sec": duration,
        "volume": vol_pct,
        "loop": loop_mode,
        "loop_supported": True,
        "shuffle": random_on,
        "shuffle_supported": True,
        "active_playlist": active_playlist,
    }


def get_mpris_players() -> list[dict[str, Any]]:
    """Return active (Playing/Paused) non-MPD MPRIS players via playerctl -a."""
    rc, raw = run_cmd(
        [
            "playerctl",
            "-a",
            "metadata",
            "--format",
            "{{playerInstance}}\t{{playerName}}\t{{status}}\t{{title}}\t{{artist}}\t{{album}}\t{{mpris:artUrl}}\t{{mpris:length}}\t{{position}}",
        ],
        timeout=1.2,
    )
    if rc != 0 or not raw:
        return []

    players: list[dict[str, Any]] = []
    for line in raw.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        while len(parts) < 9:
            parts.append("")
        p_inst, p_name, status, title, artist, album, art_url, len_raw, pos_raw = parts[:9]
        p_name_clean = p_name.strip()
        p_inst_clean = p_inst.strip()
        if p_name_clean.lower().startswith(("mpd", "mpdris")):
            continue
        if status not in ("Playing", "Paused"):
            continue
        title = title.strip()
        artist = artist.strip()
        if not title and not artist:
            continue

        dur_sec = None
        len_us = _safe_float(len_raw)
        if len_us is not None and len_us > 0:
            dur_sec = len_us / 1_000_000.0

        pos_sec = None
        pos_us = _safe_float(pos_raw)
        if pos_us is not None and pos_us >= 0:
            pos_sec = pos_us / 1_000_000.0

        raw_label = p_name_clean or p_inst_clean or "PLAYER"
        source_label = raw_label.split(".")[0].upper()

        players.append(
            {
                "backend": "mpris",
                "player_instance": p_inst_clean or p_name_clean,
                "player_name": p_name_clean,
                "source_label": source_label,
                "status": status,
                "title": title or "Unknown Track",
                "artist": artist,
                "album": album.strip(),
                "file": "",
                "art_url": art_url.strip(),
                "pos_sec": pos_sec,
                "duration_sec": dur_sec,
                "volume": None,
                "loop": "None",
                "loop_supported": False,
                "shuffle": False,
                "shuffle_supported": False,
                "active_playlist": None,
            }
        )
    return players


def _enrich_mpris_media(media: dict[str, Any]) -> dict[str, Any]:
    inst = media["player_instance"]
    if not inst:
        return media

    rc, pos_out = run_cmd(["playerctl", "-p", inst, "position"], timeout=0.8)
    if rc == 0 and pos_out:
        val_s = _safe_float(pos_out)
        if val_s is not None and val_s >= 0:
            media["pos_sec"] = val_s

    rc, loop_out = run_cmd(["playerctl", "-p", inst, "loop"], timeout=0.8)
    if rc == 0 and loop_out in ("None", "Playlist", "Track"):
        media["loop"] = loop_out
        media["loop_supported"] = True

    rc, shuf_out = run_cmd(["playerctl", "-p", inst, "shuffle"], timeout=0.8)
    if rc == 0 and shuf_out in ("On", "Off"):
        media["shuffle"] = shuf_out == "On"
        media["shuffle_supported"] = True

    rc, vol_out = run_cmd(["playerctl", "-p", inst, "volume"], timeout=0.8)
    if rc == 0 and vol_out:
        val = _safe_float(vol_out)
        if val is not None and 0.0 <= val <= 1.5:
            media["volume"] = max(0, min(100, int(round(val * 100))))

    return media


def select_active_media(include_extras: bool = False) -> dict[str, Any] | None:
    """Select active media using strict 4-tier MPD-first priority."""
    mpd = get_mpd_media()
    if mpd is not None and mpd["status"] == "Playing":
        return mpd

    mpris = get_mpris_players()
    for item in mpris:
        if item["status"] == "Playing":
            return _enrich_mpris_media(item) if include_extras else item

    if mpd is not None and mpd["status"] == "Paused":
        return mpd

    for item in mpris:
        if item["status"] == "Paused":
            return _enrich_mpris_media(item) if include_extras else item

    return None


def perform_action(
    action: str, value: Any = None, media: dict[str, Any] | None = None
) -> bool:
    """Execute a media action against the given (or auto-selected) active player."""
    if action == "switch-playlist":
        return switch_playlist(str(value or ""))

    if media is None:
        media = select_active_media(include_extras=False)
    if media is None:
        return False

    ok = False
    if media["backend"] == "mpd":
        if action == "play-pause":
            if media["status"] == "Playing":
                ok, _ = mpd_command("pause 1")
            else:
                ok, _ = mpd_command("pause 0")
                if not ok:
                    ok, _ = mpd_command("play")
        elif action == "next":
            ok, _ = mpd_command("next")
        elif action == "previous":
            ok, _ = mpd_command("previous")
        elif action == "shuffle":
            if value is None:
                target = 0 if media.get("shuffle") else 1
            elif isinstance(value, bool):
                target = 1 if value else 0
            else:
                target = 1 if str(value).lower() in ("1", "on", "true") else 0
            ok, _ = mpd_command(f"random {target}")
        elif action == "loop":
            mode = str(value or "None")
            if mode == "Playlist":
                ok, _ = mpd_command("repeat 1", "single 0")
            elif mode == "Track":
                ok, _ = mpd_command("repeat 1", "single 1")
            else:
                ok, _ = mpd_command("repeat 0", "single 0")
        elif action == "seek":
            sec = max(0.0, float(value or 0.0))
            ok, _ = mpd_command(f"seekcur {sec:.2f}")
        elif action == "volume":
            vol = max(0, min(100, int(round(float(value or 0)))))
            ok, _ = mpd_command(f"setvol {vol}")
    else:
        inst = media["player_instance"]
        base = ["playerctl", "-p", inst]
        if action in ("play-pause", "next", "previous"):
            rc, _ = run_cmd([*base, action], timeout=1.2)
            ok = rc == 0
        elif action == "shuffle":
            target = (
                "Toggle"
                if value is None
                else ("On" if str(value).lower() in ("1", "on", "true") else "Off")
            )
            rc, _ = run_cmd([*base, "shuffle", target], timeout=1.2)
            ok = rc == 0
        elif action == "loop":
            rc, _ = run_cmd([*base, "loop", str(value or "None")], timeout=1.2)
            ok = rc == 0
        elif action == "seek":
            sec = max(0.0, float(value or 0.0))
            rc, _ = run_cmd([*base, "position", f"{sec:.2f}"], timeout=1.2)
            ok = rc == 0
        elif action == "volume":
            vol_f = max(0.0, min(1.0, float(value or 0) / 100.0))
            rc, _ = run_cmd([*base, "volume", f"{vol_f:.3f}"], timeout=1.2)
            ok = rc == 0

    if ok:
        notify_waybar()
    return ok


def extract_mpd_art(rel_file: str, dest_raw_path: str) -> bool:
    """Extract embedded track cover art via rmpc or fall back to folder cover images."""
    try:
        res = subprocess.run(
            ["rmpc", "albumart", "--output", dest_raw_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.0,
            check=False,
        )
        if (
            res.returncode == 0
            and os.path.isfile(dest_raw_path)
            and os.path.getsize(dest_raw_path) > 0
        ):
            return True
    except Exception:
        pass

    if rel_file:
        folder = MUSIC_DIR / Path(rel_file).parent
        if folder.is_dir():
            try:
                for entry in sorted(folder.iterdir()):
                    if (
                        entry.is_file()
                        and entry.stem.lower() in COVER_STEMS
                        and entry.suffix.lower() in COVER_EXTS
                    ):
                        shutil.copyfile(entry, dest_raw_path)
                        return True
            except OSError:
                pass
    return False


def format_waybar_json(max_len: int = 34) -> str:
    """Render Waybar custom/media JSON payload using the unified priority logic."""
    if max_len < 10:
        max_len = 34

    media = select_active_media(include_extras=False)
    if media is None:
        return json.dumps({"text": "", "class": "stopped"}, ensure_ascii=False)

    artist = media["artist"]
    title = media["title"]
    full_meta = f"{artist} - {title}" if artist else title
    if not full_meta:
        return json.dumps({"text": "", "class": "stopped"}, ensure_ascii=False)

    meta = full_meta
    if len(meta) > max_len:
        meta = meta[: max_len - 1] + "…"

    is_paused = media["status"] == "Paused"
    icon = "󰏤" if is_paused else "󰎈"
    cls = "paused" if is_paused else "playing"
    source = media["source_label"]

    return json.dumps(
        {
            "text": f"{icon} {meta}",
            "tooltip": f"{source} · {media['status']}: {full_meta}",
            "class": cls,
        },
        ensure_ascii=False,
    )


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(format_waybar_json(34))
        return 0

    cmd = argv[1]
    if cmd == "waybar":
        max_len = 34
        if len(argv) >= 3 and argv[2].isdigit():
            max_len = int(argv[2])
        print(format_waybar_json(max_len))
        return 0

    if cmd == "status-json":
        media = select_active_media(include_extras=True)
        print(json.dumps(media, indent=2, ensure_ascii=False))
        return 0

    if cmd == "action":
        act = argv[2] if len(argv) >= 3 else "play-pause"
        val = argv[3] if len(argv) >= 4 else None
        ok = perform_action(act, val)
        return 0 if ok else 1

    if cmd == "switch-playlist":
        pl_name = argv[2] if len(argv) >= 3 else ""
        return 0 if switch_playlist(pl_name) else 1

    print(f"Unknown command: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
