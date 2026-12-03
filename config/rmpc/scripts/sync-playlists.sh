#!/usr/bin/env python3
"""On-demand smart folder-to-M3U playlist synchronizer for MPD and rmpc."""

from __future__ import annotations

import argparse
import fcntl
import os
import re
import subprocess
import tempfile
from pathlib import Path

CONFIGURED_MUSIC_DIR = "__MUSIC_DIR__"
FOLDERS = ("Calm", "Headrape", "JapaneseSongs")
MIX_NAME = "MixOfAll"
AUDIO_EXTS = {
    ".mp3",
    ".opus",
    ".flac",
    ".ogg",
    ".m4a",
    ".wav",
    ".aac",
    ".wma",
    ".alac",
    ".aiff",
    ".aif",
    ".wv",
    ".ape",
    ".mpc",
    ".mp4",
    ".webm",
    ".mka",
}
MPD_HOST = os.environ.get("MPD_HOST", "127.0.0.1")
MPD_PORT = os.environ.get("MPD_PORT", "6600")
LOCK_FILE = (
    Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir())
    / f"rmpc-sync-playlists-{os.getuid()}.lock"
)


def read_mpd_conf_value(key: str) -> Path | None:
    """Parse a quoted directory setting from mpd.conf if present."""
    xdg_cfg = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    conf_path = xdg_cfg / "mpd/mpd.conf"
    if not conf_path.is_file():
        return None
    pattern = re.compile(rf'^\s*{re.escape(key)}\s+"([^"]+)"', re.MULTILINE)
    try:
        text = conf_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    m = pattern.search(text)
    if not m:
        return None
    val = os.path.expandvars(m.group(1).strip())
    return Path(val).expanduser()


def resolve_music_dir(cli_override: str | None = None) -> Path:
    """Resolve MPD music_directory from CLI, env, rendered placeholder, or mpd.conf."""
    if cli_override:
        return Path(os.path.expandvars(cli_override)).expanduser()
    env_dir = os.environ.get("MPD_MUSIC_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    if CONFIGURED_MUSIC_DIR and CONFIGURED_MUSIC_DIR != "__MUSIC_DIR__":
        return Path(os.path.expandvars(CONFIGURED_MUSIC_DIR)).expanduser()
    conf_dir = read_mpd_conf_value("music_directory")
    if conf_dir is not None:
        return conf_dir
    desktop_default = Path.home() / "Games_HDD1/MainMusicFolder/Music"
    if desktop_default.is_dir():
        return desktop_default
    return Path.home() / "Music"


def resolve_playlist_dir(cli_override: str | None = None) -> Path:
    """Resolve MPD playlist_directory from CLI, env, mpd.conf, or XDG default."""
    if cli_override:
        return Path(os.path.expandvars(cli_override)).expanduser()
    env_dir = os.environ.get("MPD_PLAYLIST_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    conf_dir = read_mpd_conf_value("playlist_directory")
    if conf_dir is not None:
        return conf_dir
    xdg_data = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local/share"))
    return xdg_data / "mpd/playlists"


def notify_rmpc(message: str, level: str = "info", timeout_ms: int = 5000) -> None:
    """Send a status bar message to a running rmpc instance if present."""
    pid = os.environ.get("PID", "").strip()
    cmd = ["rmpc", "remote"]
    if pid:
        cmd.extend(["--pid", pid])
    else:
        try:
            chk = subprocess.run(
                ["pgrep", "-x", "rmpc"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if chk.returncode != 0:
                return
        except OSError:
            return
    cmd.extend(["status", "--level", level, "--timeout", str(timeout_ms), message])
    try:
        subprocess.run(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except OSError:
        pass


def scan_folder(music_dir: Path, folder: str) -> list[str]:
    """Scan a music subfolder recursively, ignoring hidden files/dirs."""
    root = music_dir / folder
    if not root.is_dir():
        return []
    tracks: list[str] = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        dir_p = Path(dirpath)
        for fname in filenames:
            if fname.startswith("."):
                continue
            if Path(fname).suffix.lower() not in AUDIO_EXTS:
                continue
            rel = (dir_p / fname).relative_to(music_dir).as_posix()
            tracks.append(rel)
    tracks.sort(key=lambda s: (s.casefold(), s))
    return tracks


def read_existing_m3u(path: Path) -> list[str] | None:
    """Read non-empty, non-comment entries from an existing .m3u playlist."""
    if not path.is_file():
        return None
    lines: list[str] = []
    for raw in path.read_text(encoding="utf-8", errors="surrogateescape").splitlines():
        line = raw.rstrip("\r\n")
        if not line or line.startswith("#"):
            continue
        lines.append(line)
    return lines


def atomic_write_m3u(dest: Path, tracks: list[str]) -> None:
    """Atomically write an .m3u playlist file."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    content = "\n".join(tracks) + ("\n" if tracks else "")
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{dest.stem}.", suffix=".tmp", dir=str(dest.parent)
    )
    try:
        with os.fdopen(
            fd, "w", encoding="utf-8", errors="surrogateescape", newline="\n"
        ) as fh:
            fh.write(content)
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, dest)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def sync_single_playlist(playlist_dir: Path, name: str, new_tracks: list[str]) -> str | None:
    """Rewrite playlist only if changed; return concise delta string or None."""
    dest = playlist_dir / f"{name}.m3u"
    old_tracks = read_existing_m3u(dest)
    if old_tracks == new_tracks:
        return None

    old_set = set(old_tracks) if old_tracks is not None else set()
    new_set = set(new_tracks)
    added = len(new_set - old_set)
    removed = len(old_set - new_set)

    if added > 0 and removed > 0:
        delta = f"+{added}/-{removed}"
    elif added > 0:
        delta = f"+{added}"
    elif removed > 0:
        delta = f"-{removed}"
    else:
        delta = "reordered"

    atomic_write_m3u(dest, new_tracks)
    return f"{name} ({delta})"


def mpd_song_count() -> int:
    """Return number of songs currently in MPD's database, or -1 on error."""
    try:
        res = subprocess.run(
            ["mpc", "-h", MPD_HOST, "-p", MPD_PORT, "stats"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=False,
        )
    except OSError:
        return -1
    if res.returncode != 0:
        return -1
    for line in res.stdout.splitlines():
        if line.startswith("Songs:"):
            try:
                return int(line.split(":", 1)[1].strip())
            except ValueError:
                return -1
    return -1


def run_mpd_update() -> None:
    """Run mpc update --wait so newly discovered audio files are indexed."""
    try:
        subprocess.run(
            ["mpc", "-h", MPD_HOST, "-p", MPD_PORT, "update", "--wait"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except OSError:
        pass


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Sync folder-based .m3u playlists for MPD and rmpc."
    )
    parser.add_argument("--music-dir", help="Override MPD music directory")
    parser.add_argument("--playlist-dir", help="Override MPD playlist directory")
    args = parser.parse_args()

    music_dir = resolve_music_dir(args.music_dir)
    playlist_dir = resolve_playlist_dir(args.playlist_dir)
    playlist_dir.mkdir(parents=True, exist_ok=True)
    LOCK_FILE.parent.mkdir(parents=True, exist_ok=True)

    with LOCK_FILE.open("w", encoding="utf-8") as lock_fh:
        try:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            msg = "Playlist check already running"
            print(msg)
            notify_rmpc(msg, level="info", timeout_ms=3000)
            return 0

        if not music_dir.is_dir():
            msg = f"Music directory not found: {music_dir}"
            print(msg)
            notify_rmpc(msg, level="error", timeout_ms=5000)
            return 1

        folder_tracks: dict[str, list[str]] = {}
        changes: list[str] = []

        for folder in FOLDERS:
            tracks = scan_folder(music_dir, folder)
            folder_tracks[folder] = tracks
            delta = sync_single_playlist(playlist_dir, folder, tracks)
            if delta is not None:
                changes.append(delta)

        mix_tracks = (
            folder_tracks["Calm"]
            + folder_tracks["Headrape"]
            + folder_tracks["JapaneseSongs"]
        )
        mix_delta = sync_single_playlist(playlist_dir, MIX_NAME, mix_tracks)
        if mix_delta is not None:
            changes.append(mix_delta)

        if changes or mpd_song_count() == 0:
            run_mpd_update()

        if changes:
            msg = "Playlists updated: " + ", ".join(changes)
        else:
            msg = "Playlists checked: no changes"

        print(msg)
        notify_rmpc(msg, level="info", timeout_ms=5000)
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
