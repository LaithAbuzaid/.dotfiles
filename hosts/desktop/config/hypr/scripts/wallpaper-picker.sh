#!/usr/bin/env bash
set -euo pipefail

WALL_BASE="$HOME/Desktop/Wallpaper"
THUMB_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/hypr-wall-thumbs"
THEME="$HOME/.config/rofi/wallpaper-grid.rasi"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/hypr-theme/state.json"
SET_SCRIPT="$HOME/.config/hypr/scripts/wallpaper-set.sh"

MODE="scoped"
case "${1:-}" in
    --thumbs-only) MODE="thumbs-only" ;;
    --all)         MODE="all" ;;
    "")            MODE="scoped" ;;
    *)
        echo "Usage: $(basename "$0") [--thumbs-only|--all]" >&2
        exit 1
        ;;
esac

if [ "$MODE" != "thumbs-only" ]; then
    # Toggle off if wallpaper picker is already open
    if pkill -f 'rofi.*wallpaper-grid\.rasi' 2>/dev/null; then
        exit 0
    fi
    # Release grab from any other open Rofi overlay
    if pgrep -x rofi >/dev/null 2>&1; then
        pkill -x rofi 2>/dev/null || true
        for _ in $(seq 1 20); do
            pgrep -x rofi >/dev/null 2>&1 || break
            sleep 0.05
        done
    fi
fi

mkdir -p "$THUMB_DIR"

python3 - "$MODE" "$WALL_BASE" "$THUMB_DIR" "$THEME" "$STATE_FILE" "$SET_SCRIPT" <<'PY'
import concurrent.futures
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path
from PIL import Image, ImageOps

mode, wall_base_s, thumb_dir_s, rofi_theme, state_file_s, set_script = sys.argv[1:7]
wall_base = Path(wall_base_s)
thumb_dir = Path(thumb_dir_s)
state_file = Path(state_file_s)
exts = {".jpg", ".jpeg", ".png", ".webp"}

active_theme = "noir-obsidian-crimson"
if state_file.is_file():
    try:
        active_theme = json.loads(state_file.read_text(encoding="utf-8")).get("active_theme", active_theme)
    except Exception:
        pass


def collect_images(scope: str) -> list[tuple[str, Path]]:
    items: list[tuple[str, Path]] = []
    if scope == "scoped":
        tdir = wall_base / active_theme
        if tdir.is_dir():
            for p in sorted(tdir.iterdir(), key=lambda x: x.name.lower()):
                if p.is_file() and p.suffix.lower() in exts:
                    items.append((p.name, p))
        return items

    for sub in sorted(wall_base.iterdir(), key=lambda x: x.name.lower()):
        if not sub.is_dir():
            continue
        for p in sorted(sub.iterdir(), key=lambda x: x.name.lower()):
            if p.is_file() and p.suffix.lower() in exts:
                items.append((f"[{sub.name}] {p.name}", p))
    return items


def ensure_thumb(img_path: Path) -> Path:
    st = img_path.stat()
    key = hashlib.sha1(f"{img_path.resolve()}:{st.st_mtime_ns}".encode("utf-8")).hexdigest()
    thumb = thumb_dir / f"{key}.png"
    if not thumb.is_file():
        tmp = thumb_dir / f".{key}.{os.getpid()}.png"
        with Image.open(img_path) as im:
            im = ImageOps.exif_transpose(im)
            fitted = ImageOps.fit(im.convert("RGB"), (280, 158), method=Image.Resampling.LANCZOS)
            fitted.save(tmp, format="PNG", optimize=False)
        os.replace(tmp, thumb)
    return thumb


def ensure_thumbs_parallel(paths: list[Path]) -> dict[Path, Path]:
    results: dict[Path, Path] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 4)) as pool:
        fut_map = {pool.submit(ensure_thumb, p): p for p in paths}
        for fut in concurrent.futures.as_completed(fut_map):
            p = fut_map[fut]
            try:
                results[p] = fut.result()
            except Exception:
                results[p] = p
    return results


if mode == "thumbs-only":
    all_items = collect_images("all")
    ensure_thumbs_parallel([p for _, p in all_items])
    print(f"Generated/verified {len(all_items)} thumbnails in {thumb_dir}")
    sys.exit(0)


def pick_with_rofi(scope: str) -> str | None:
    items = collect_images(scope)
    if not items:
        if scope == "scoped":
            items = collect_images("all")
            scope = "all"
        if not items:
            subprocess.run(
                ["notify-send", "-a", "Wallpaper", "No wallpapers found", f"{wall_base} is empty"],
                check=False,
            )
            return None

    thumbs = ensure_thumbs_parallel([p for _, p in items])

    lines: list[bytes] = []
    targets: list[str] = []
    if scope == "scoped":
        lines.append(b"  [ All Wallpapers ]\x00icon\x1fview-grid-symbolic")
        targets.append("__ALL__")
        prompt = f"Wall ({active_theme})"
    else:
        prompt = "Wall (All)"

    for label, path in items:
        thumb = thumbs.get(path, path)
        lines.append(f"{label}\x00icon\x1f{thumb}".encode("utf-8"))
        targets.append(str(path))

    payload = b"\n".join(lines) + b"\n"
    res = subprocess.run(
        [
            "rofi",
            "-dmenu",
            "-i",
            "-show-icons",
            "-format",
            "i",
            "-p",
            prompt,
            "-theme",
            rofi_theme,
        ],
        input=payload,
        stdout=subprocess.PIPE,
        check=False,
    )
    if res.returncode != 0:
        return None
    idx_str = res.stdout.decode("utf-8", errors="ignore").strip()
    if not idx_str.isdigit():
        return None
    idx = int(idx_str)
    if 0 <= idx < len(targets):
        return targets[idx]
    return None


chosen = pick_with_rofi("all" if mode == "all" else "scoped")
if chosen == "__ALL__":
    chosen = pick_with_rofi("all")

if chosen and Path(chosen).is_file():
    subprocess.run([set_script, chosen], check=False)
PY
