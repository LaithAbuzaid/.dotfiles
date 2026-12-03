#!/usr/bin/env python3
"""Automatic synced-lyrics (.lrc) extractor and LRCLIB fetcher for rmpc."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

CONFIGURED_MUSIC_DIR = "__MUSIC_DIR__"
MISS_TTL_SECONDS = 14 * 24 * 60 * 60
MPD_HOST = os.environ.get("MPD_HOST", "127.0.0.1")
MPD_PORT = os.environ.get("MPD_PORT", "6600")
LRCLIB_BASE = "https://lrclib.net"
HTTP_TIMEOUT = 5.0
MAX_HTTP_REQUESTS = 6

SYNCED_LINE_RE = re.compile(r"^\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]", re.MULTILINE)
META_HEADER_RE = re.compile(r"^\[(?:ar|al|ti):.*\]\r?$", re.IGNORECASE | re.MULTILINE)
YT_ID_RE = re.compile(r"\s*\[[A-Za-z0-9_-]{11}\]\s*$")
JP_BRACKET_RE = re.compile(r"【[^】]*】")
SQUARE_TAG_RE = re.compile(r"(?:SV)?\[[^\]]*\]")
PAREN_NOISE_RE = re.compile(
    r"\((?:official(?:\s+music)?\s+video|official\s+audio|music\s+video|"
    r"lyrics?(?:\s+video)?|audio|album\s+version|full\s+album|"
    r"remaster(?:ed)?(?:\s+\d{4})?|cover|utau\s*カバー|synthesizer\s*v\s*cover|"
    r"\d{4}\s+remaster)\)",
    re.IGNORECASE,
)


def read_mpd_conf_music_dir() -> Path | None:
    """Parse music_directory from ~/.config/mpd/mpd.conf if present."""
    xdg_cfg = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    conf_path = xdg_cfg / "mpd/mpd.conf"
    if not conf_path.is_file():
        return None
    try:
        text = conf_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    m = re.search(r'^\s*music_directory\s+"([^"]+)"', text, re.MULTILINE)
    if not m:
        return None
    val = os.path.expandvars(m.group(1).strip())
    return Path(val).expanduser()


def resolve_music_dir() -> Path:
    """Resolve MPD music_directory from env, rendered placeholder, or mpd.conf."""
    env_dir = os.environ.get("MPD_MUSIC_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    if CONFIGURED_MUSIC_DIR and CONFIGURED_MUSIC_DIR != "__MUSIC_DIR__":
        return Path(os.path.expandvars(CONFIGURED_MUSIC_DIR)).expanduser()
    conf_dir = read_mpd_conf_music_dir()
    if conf_dir is not None:
        return conf_dir
    desktop_default = Path.home() / "Games_HDD1/MainMusicFolder/Music"
    if desktop_default.is_dir():
        return desktop_default
    return Path.home() / "Music"


def resolve_lyrics_dir() -> Path:
    env_dir = os.environ.get("RMPC_LYRICS_DIR", "").strip()
    if env_dir:
        return Path(os.path.expandvars(env_dir)).expanduser()
    xdg_data = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local/share"))
    return xdg_data / "rmpc/lyrics"


def resolve_miss_cache_path() -> Path:
    xdg_cache = Path(os.environ.get("XDG_CACHE_HOME") or (Path.home() / ".cache"))
    return xdg_cache / "rmpc/lyrics-miss-cache.json"


MUSIC_DIR = resolve_music_dir()
LYRICS_DIR = resolve_lyrics_dir()
MISS_CACHE_PATH = resolve_miss_cache_path()
CACHE_LOCK_PATH = (
    Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir())
    / f"rmpc-lyrics-cache-{os.getuid()}.lock"
)


def parse_duration(raw: str | None) -> float:
    """Parse duration from seconds string or MM:SS / HH:MM:SS."""
    if not raw:
        return 0.0
    s = raw.strip()
    if not s:
        return 0.0
    if ":" in s:
        parts = s.split(":")
        try:
            nums = [float(p) for p in parts]
        except ValueError:
            return 0.0
        total = 0.0
        for n in nums:
            total = total * 60.0 + n
        return total
    try:
        return float(s)
    except ValueError:
        return 0.0


def clean_text(text: str) -> str:
    """Normalize track title or artist strings from YouTube/tag noise."""
    s = text.replace("⧸", "/").strip()
    s = YT_ID_RE.sub("", s)
    s = JP_BRACKET_RE.sub(" ", s)
    s = SQUARE_TAG_RE.sub(" ", s)
    s = PAREN_NOISE_RE.sub(" ", s)
    s = re.sub(r"\s+", " ", s).strip(" -~|/\t\r\n")
    return s


def norm_tokens(text: str) -> set[str]:
    """Extract lowercase alphanumeric/Unicode word tokens for fuzzy matching."""
    cleaned = clean_text(text).casefold()
    return {tok for tok in re.findall(r"[\w]+", cleaned) if len(tok) >= 1}


def token_similarity(a: str, b: str) -> float:
    ta, tb = norm_tokens(a), norm_tokens(b)
    if not ta or not tb:
        return 0.0
    return len(ta & tb) / max(len(ta), len(tb))


def rmpc_remote(*args: str) -> None:
    """Invoke rmpc remote safely against the calling PID or running instance."""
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
    cmd.extend(args)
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


def notify_status(message: str, level: str = "info", timeout_ms: int = 3500) -> None:
    rmpc_remote("status", "--level", level, "--timeout", str(timeout_ms), message)


def index_lrc(lrc_path: Path) -> None:
    rmpc_remote("indexlrc", "--path", str(lrc_path))


def load_miss_cache() -> dict[str, float]:
    if not MISS_CACHE_PATH.is_file():
        return {}
    try:
        data = json.loads(MISS_CACHE_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return {
                str(k): float(v)
                for k, v in data.items()
                if isinstance(v, (int, float))
            }
    except Exception:
        pass
    return {}


def save_miss_cache(data: dict[str, float]) -> None:
    MISS_CACHE_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=".miss-cache.", suffix=".tmp", dir=str(MISS_CACHE_PATH.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, ensure_ascii=False)
            fh.write("\n")
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, MISS_CACHE_PATH)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass


def is_miss_cached(rel_file: str) -> bool:
    CACHE_LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with CACHE_LOCK_PATH.open("w", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_SH)
        cache = load_miss_cache()
        ts = cache.get(rel_file)
        if ts is None:
            return False
        return (time.time() - ts) < MISS_TTL_SECONDS


def update_miss_cache(rel_file: str, missed: bool) -> None:
    CACHE_LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with CACHE_LOCK_PATH.open("w", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        cache = load_miss_cache()
        now = time.time()
        cache = {k: v for k, v in cache.items() if (now - v) < MISS_TTL_SECONDS}
        if missed:
            cache[rel_file] = now
        else:
            cache.pop(rel_file, None)
        save_miss_cache(cache)


def probe_audio(audio_path: Path) -> tuple[dict[str, str], float, str | None]:
    """Read tags, duration, and any embedded synced lyrics via ffprobe."""
    if not audio_path.is_file():
        return {}, 0.0, None
    try:
        res = subprocess.run(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration:format_tags:stream_tags",
                "-of",
                "json",
                str(audio_path),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}, 0.0, None
    if res.returncode != 0 or not res.stdout.strip():
        return {}, 0.0, None
    try:
        payload = json.loads(res.stdout)
    except Exception:
        return {}, 0.0, None

    fmt = payload.get("format") or {}
    duration = parse_duration(str(fmt.get("duration") or ""))

    merged_tags: dict[str, str] = {}
    tag_sources: list[dict[str, Any]] = []
    if isinstance(fmt.get("tags"), dict):
        tag_sources.append(fmt["tags"])
    for stream in payload.get("streams") or []:
        if isinstance(stream, dict) and isinstance(stream.get("tags"), dict):
            tag_sources.append(stream["tags"])

    embedded_synced: str | None = None
    lyric_keys = {
        "lyrics",
        "lyrics-eng",
        "syncedlyrics",
        "unsyncedlyrics",
        "uslt",
        "sylt",
    }
    for src in tag_sources:
        for k, v in src.items():
            if not isinstance(v, str):
                continue
            lk = k.casefold()
            if lk not in merged_tags and v.strip():
                merged_tags[lk] = v.strip()
            if lk in lyric_keys and SYNCED_LINE_RE.search(v):
                embedded_synced = v.strip()

    return merged_tags, duration, embedded_synced


def build_candidates(
    mpd_artist: str, mpd_title: str, mpd_album: str, stem: str
) -> list[tuple[str, str, str]]:
    """Build prioritized (artist, title, album) lookup candidates."""
    candidates: list[tuple[str, str, str]] = []
    seen: set[tuple[str, str, str]] = set()

    def add(artist: str, title: str, album: str = "") -> None:
        a = artist.strip()
        t = title.strip()
        al = album.strip()
        if not t:
            return
        key = (a, t, al)
        if key not in seen:
            seen.add(key)
            candidates.append(key)

    if mpd_title:
        add(mpd_artist, mpd_title, mpd_album)
        if mpd_album:
            add(mpd_artist, mpd_title, "")

    raw_sources = []
    if mpd_title:
        raw_sources.append(mpd_title)
    if stem:
        raw_sources.append(stem)

    for src in raw_sources:
        segments = [src]
        if "~" in src:
            segments.extend(part.strip() for part in src.split("~") if part.strip())
        for seg in segments:
            cleaned = clean_text(seg)
            if not cleaned:
                continue
            if " - " in cleaned:
                left, right = [p.strip() for p in cleaned.split(" - ", 1)]
                add(left, right, "")
                if mpd_artist:
                    add(mpd_artist, left, "")
                    add(mpd_artist, right, "")
            elif mpd_artist:
                add(mpd_artist, cleaned, "")
            else:
                add("", cleaned, "")

    return candidates


def lrclib_request(endpoint: str, params: dict[str, str]) -> tuple[Any, bool]:
    """Perform a single LRCLIB GET request. Returns (json_data, had_network_error)."""
    filtered = {k: v for k, v in params.items() if v}
    url = f"{LRCLIB_BASE}{endpoint}?{urllib.parse.urlencode(filtered)}"
    version = os.environ.get("VERSION", "0.11.0")
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "rmpc-lyrics-fetcher/1.0 (https://rmpc.mierak.dev)",
            "Lrclib-Client": f"rmpc-{version}",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            return json.loads(body), False
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None, False
        return None, True
    except Exception:
        return None, True


def score_search_item(
    item: dict[str, Any], target_artist: str, target_title: str, duration: float
) -> float:
    """Score a search result item; return -1 if incompatible."""
    synced = item.get("syncedLyrics")
    if not isinstance(synced, str) or not SYNCED_LINE_RE.search(synced):
        return -1.0

    cand_dur = float(item.get("duration") or 0.0)
    if duration > 0 and cand_dur > 0 and abs(cand_dur - duration) > 25.0:
        return -1.0

    item_title = str(item.get("trackName") or item.get("name") or "")
    item_artist = str(item.get("artistName") or "")

    title_sim = token_similarity(target_title, item_title)
    artist_sim = token_similarity(target_artist, item_artist) if target_artist else 0.5
    if title_sim < 0.25 and artist_sim < 0.4:
        return -1.0

    dur_score = 0.0
    if duration > 0 and cand_dur > 0:
        dur_score = max(0.0, 1.0 - abs(cand_dur - duration) / 25.0)

    return title_sim * 3.0 + artist_sim * 2.0 + dur_score


def fetch_from_lrclib(
    candidates: list[tuple[str, str, str]], duration: float
) -> tuple[str | None, bool]:
    """Query LRCLIB /api/get then /api/search with a strict request budget."""
    req_count = 0
    any_success_http = False
    any_net_error = False

    # Stage 1: Exact /api/get (up to 3 attempts)
    for artist, title, album in candidates[:3]:
        if req_count >= MAX_HTTP_REQUESTS:
            break
        if not artist:
            continue
        params = {"artist_name": artist, "track_name": title}
        if album:
            params["album_name"] = album
        if duration > 0:
            params["duration"] = str(int(round(duration)))
        req_count += 1
        data, net_err = lrclib_request("/api/get", params)
        if net_err:
            any_net_error = True
            continue
        any_success_http = True
        if isinstance(data, dict):
            synced = data.get("syncedLyrics")
            if isinstance(synced, str) and SYNCED_LINE_RE.search(synced):
                return synced.strip(), False

    # Stage 2: Search /api/search across remaining budget
    search_queries: list[dict[str, str]] = []
    seen_q: set[tuple[str, str, str]] = set()
    for artist, title, _ in candidates:
        if artist and title:
            k = (artist, title, "")
            if k not in seen_q:
                seen_q.add(k)
                search_queries.append({"artist_name": artist, "track_name": title})
        q_str = f"{artist} {title}".strip() if artist else title
        if q_str:
            kq = ("", "", q_str)
            if kq not in seen_q:
                seen_q.add(kq)
                search_queries.append({"q": q_str})

    best_synced: str | None = None
    best_score = -1.0
    ref_artist, ref_title, _ = candidates[0] if candidates else ("", "", "")

    for qparams in search_queries:
        if req_count >= MAX_HTTP_REQUESTS:
            break
        req_count += 1
        data, net_err = lrclib_request("/api/search", qparams)
        if net_err:
            any_net_error = True
            continue
        any_success_http = True
        if not isinstance(data, list):
            continue
        t_artist = qparams.get("artist_name") or ref_artist
        t_title = qparams.get("track_name") or ref_title
        for item in data:
            if not isinstance(item, dict):
                continue
            sc = score_search_item(item, t_artist, t_title, duration)
            if sc > best_score:
                best_score = sc
                best_synced = str(item["syncedLyrics"]).strip()
        if best_score >= 4.0:
            break

    transient_only = any_net_error and not any_success_http
    return best_synced, transient_only


def write_lrc_atomic(
    lrc_path: Path, body: str, artist: str, album: str, title: str
) -> None:
    """Write .lrc file atomically with exact MPD-matching metadata headers."""
    lrc_path.parent.mkdir(parents=True, exist_ok=True)
    cleaned_body = META_HEADER_RE.sub("", body).lstrip("\r\n")
    headers: list[str] = []
    if artist:
        headers.append(f"[ar:{artist}]")
    if album:
        headers.append(f"[al:{album}]")
    if title:
        headers.append(f"[ti:{title}]")
    content = ("\n".join(headers) + "\n" if headers else "") + cleaned_body.rstrip() + "\n"

    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{lrc_path.stem}.", suffix=".tmp", dir=str(lrc_path.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, lrc_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def resolve_rel_file(cli_file: str | None) -> str:
    if cli_file:
        p = Path(cli_file)
        if p.is_absolute():
            try:
                return p.relative_to(MUSIC_DIR).as_posix()
            except ValueError:
                return p.name
        return cli_file
    env_file = (
        os.environ.get("FILE") or os.environ.get("CURRENT_SONG") or ""
    ).strip()
    if env_file:
        return env_file
    try:
        res = subprocess.run(
            ["mpc", "-h", MPD_HOST, "-p", MPD_PORT, "current", "-f", "%file%"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=False,
        )
        return res.stdout.strip()
    except OSError:
        return ""


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch synced .lrc lyrics for rmpc.")
    parser.add_argument("--force", action="store_true", help="Ignore existing .lrc and miss cache")
    parser.add_argument("--file", help="Relative path under music_directory (or absolute path)")
    args = parser.parse_args()

    rel_file = resolve_rel_file(args.file)
    if not rel_file:
        return 0

    lrc_env = os.environ.get("LRC_FILE", "").strip()
    if lrc_env and not args.file:
        lrc_path = Path(lrc_env)
    else:
        lrc_path = LYRICS_DIR / Path(rel_file).with_suffix(".lrc")

    if not args.force:
        if (
            os.environ.get("HAS_LRC") == "true"
            and lrc_path.is_file()
            and lrc_path.stat().st_size > 0
        ):
            return 0
        if lrc_path.is_file() and lrc_path.stat().st_size > 0:
            index_lrc(lrc_path)
            return 0
        if is_miss_cached(rel_file):
            return 0

    audio_path = MUSIC_DIR / rel_file
    probe_tags, probe_dur, embedded_synced = probe_audio(audio_path)

    # When --file is passed explicitly via CLI, ignore stale env tags from a running rmpc song
    use_env_tags = not bool(args.file)
    mpd_artist = (
        (os.environ.get("ARTIST") or "").strip() if use_env_tags else ""
    ) or probe_tags.get("artist", "")
    mpd_title = (
        (os.environ.get("TITLE") or "").strip() if use_env_tags else ""
    ) or probe_tags.get("title", "")
    mpd_album = (
        (os.environ.get("ALBUM") or "").strip() if use_env_tags else ""
    ) or probe_tags.get("album", "")
    duration = parse_duration(os.environ.get("DURATION") if use_env_tags else "") or probe_dur

    stem = Path(rel_file).stem
    display_name = (
        f"{mpd_artist} - {mpd_title}"
        if (mpd_artist and mpd_title)
        else (mpd_title or clean_text(stem))
    )

    if embedded_synced:
        write_lrc_atomic(lrc_path, embedded_synced, mpd_artist, mpd_album, mpd_title)
        update_miss_cache(rel_file, missed=False)
        index_lrc(lrc_path)
        if args.force or args.file:
            print(f"Lyrics extracted (embedded): {lrc_path}")
        if args.force:
            notify_status(f"Lyrics loaded: {display_name}", level="info")
        return 0

    candidates = build_candidates(mpd_artist, mpd_title, mpd_album, stem)
    if not candidates:
        return 0

    synced, transient_err = fetch_from_lrclib(candidates, duration)
    if synced:
        write_lrc_atomic(lrc_path, synced, mpd_artist, mpd_album, mpd_title)
        update_miss_cache(rel_file, missed=False)
        index_lrc(lrc_path)
        if args.force or args.file:
            print(f"Lyrics downloaded: {lrc_path}")
        if args.force or os.environ.get("PID"):
            notify_status(f"Lyrics loaded: {display_name}", level="info", timeout_ms=3000)
        return 0

    if not transient_err:
        update_miss_cache(rel_file, missed=True)

    if args.force or args.file:
        print(f"No synced lyrics found: {display_name}")
    if args.force:
        notify_status(f"No synced lyrics found: {display_name}", level="warn")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
