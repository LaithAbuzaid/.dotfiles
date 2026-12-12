#!/usr/bin/env bash
set -euo pipefail

WALL_BASE="$HOME/Desktop/Wallpaper"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/hypr-thumbs"
THEME="$HOME/.config/rofi/wallpaper-grid.rasi"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/hypr-theme/state.json"
CUR_WALL_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/current_wallpaper"
THUMB_SCRIPT="$HOME/.config/hypr/scripts/thumb-cache.py"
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

if [ "$MODE" = "thumbs-only" ]; then
    exec python3 "$THUMB_SCRIPT" --warm --root "$WALL_BASE" --cache-dir "$CACHE_DIR"
fi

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

exec python3 - "$MODE" "$WALL_BASE" "$CACHE_DIR" "$THEME" "$STATE_FILE" "$CUR_WALL_FILE" "$THUMB_SCRIPT" "$SET_SCRIPT" <<'PY'
import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path

mode, wall_base, cache_dir, rofi_theme, state_file_s, cur_wall_s, thumb_script, set_script = sys.argv[1:9]

active_theme = "noir-obsidian-crimson"
state_file = Path(state_file_s)
if state_file.is_file():
    try:
        active_theme = json.loads(state_file.read_text(encoding="utf-8")).get("active_theme", active_theme)
    except Exception:
        pass

current_wall = ""
cur_wall_file = Path(cur_wall_s)
if cur_wall_file.is_file():
    try:
        current_wall = str(Path(cur_wall_file.read_text(encoding="utf-8").strip()).resolve())
    except Exception:
        current_wall = ""


_thumb_mod = None


def _get_thumb_mod():
    global _thumb_mod
    if _thumb_mod is None:
        spec = importlib.util.spec_from_file_location("thumb_cache", thumb_script)
        if spec is None or spec.loader is None:
            return None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _thumb_mod = mod
    return _thumb_mod


def load_scope(scope: str) -> list[dict[str, str]]:
    mod = _get_thumb_mod()
    if mod is None:
        return []
    try:
        return mod.sync_cache(Path(wall_base), Path(cache_dir), scope).get("items", [])
    except Exception:
        return []


def pick_strip(scope: str) -> tuple[str | None, str]:
    items = load_scope(scope)
    if not items and scope != "all":
        scope = "all"
        items = load_scope("all")
    if not items:
        subprocess.run(
            ["notify-send", "-a", "Wallpaper", "No wallpapers found", f"{wall_base} is empty"],
            check=False,
        )
        return None, scope

    selected_row = 0
    lines: list[bytes] = []
    for idx, item in enumerate(items):
        if item["path"] == current_wall:
            selected_row = idx
        lines.append(f"{item['label']}\x00icon\x1f{item['thumb']}".encode("utf-8"))

    payload = b"\n".join(lines) + b"\n"
    res = subprocess.run(
        [
            "rofi",
            "-dmenu",
            "-show-icons",
            "-no-custom",
            "-format",
            "i",
            "-m",
            "-1",
            "-selected-row",
            str(selected_row),
            "-kb-move-char-back",
            "",
            "-kb-move-char-forward",
            "",
            "-kb-remove-char-back",
            "",
            "-kb-element-next",
            "",
            "-kb-element-prev",
            "",
            "-kb-row-up",
            "Up,k",
            "-kb-row-down",
            "Down,j",
            "-kb-row-left",
            "Left,h",
            "-kb-row-right",
            "Right,l",
            "-kb-custom-1",
            "Tab,a",
            "-theme",
            rofi_theme,
        ],
        input=payload,
        stdout=subprocess.PIPE,
        check=False,
    )
    if res.returncode == 10:
        return "__TOGGLE_SCOPE__", scope
    if res.returncode != 0:
        return None, scope

    idx_str = res.stdout.decode("utf-8", errors="ignore").strip()
    if not idx_str.isdigit():
        return None, scope
    idx = int(idx_str)
    if 0 <= idx < len(items):
        return items[idx]["path"], scope
    return None, scope


scope = "all" if mode == "all" else active_theme
while True:
    chosen, actual_scope = pick_strip(scope)
    if chosen == "__TOGGLE_SCOPE__":
        scope = "all" if actual_scope != "all" else active_theme
        continue
    if chosen and Path(chosen).is_file():
        subprocess.run([set_script, chosen], check=False)
    break
PY
