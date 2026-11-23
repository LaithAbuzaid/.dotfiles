#!/usr/bin/env bash
# Regenerates the Papirus-Dark-Crimson icon theme (1,392 carmine folder symlinks)
# from the system's papirus-icon-theme package without storing symlinks in Git.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

TARGET_DIR="${1:-${TARGET_DIR:-$HOME/.local/share/icons/Papirus-Dark-Crimson}}"
INDEX_THEME="${2:-${INDEX_THEME:-$REPO_DIR/local/share/icons/Papirus-Dark-Crimson/index.theme}}"
SRC_BASE="/usr/share/icons/Papirus"

if [ ! -d "$SRC_BASE" ]; then
    echo "Error: $SRC_BASE not found. Install 'papirus-icon-theme' first." >&2
    exit 1
fi

if [ ! -f "$INDEX_THEME" ]; then
    echo "Error: index.theme not found at $INDEX_THEME" >&2
    exit 1
fi

mkdir -p "$TARGET_DIR"
install -m 0644 "$INDEX_THEME" "$TARGET_DIR/index.theme"

COUNT="$(
    python3 - "$SRC_BASE" "$TARGET_DIR" <<'PY'
import os
import sys

src_base = sys.argv[1]
target_base = sys.argv[2]

size_map = {
    "22x22": "22x22",
    "22x22@2x": "22x22",
    "24x24": "24x24",
    "24x24@2x": "24x24",
    "32x32": "32x32",
    "32x32@2x": "32x32",
    "48x48": "48x48",
    "48x48@2x": "48x48",
    "64x64": "64x64",
    "64x64@2x": "64x64",
    "96x96": "48x48",
    "128x128": "64x64",
}

created = 0
for dest_sz, src_sz in size_map.items():
    src_places = os.path.join(src_base, src_sz, "places")
    dest_places = os.path.join(target_base, dest_sz, "places")
    if not os.path.isdir(src_places):
        continue

    os.makedirs(dest_places, exist_ok=True)

    # Clear any stale symlinks before recreating cleanly
    for existing in os.listdir(dest_places):
        ep = os.path.join(dest_places, existing)
        if os.path.islink(ep):
            os.unlink(ep)

    for name in sorted(os.listdir(src_places)):
        full = os.path.join(src_places, name)
        if not os.path.islink(full):
            continue
        real = os.path.realpath(full)
        base = os.path.basename(real)
        if "-blue" in base and "-blue" not in name:
            carmine = os.path.join(src_places, base.replace("-blue", "-carmine", 1))
            if os.path.exists(carmine):
                os.symlink(carmine, os.path.join(dest_places, name))
                created += 1

print(created)
PY
)"

if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -f -t "$TARGET_DIR" >/dev/null 2>&1 || true
fi

echo "Papirus-Dark-Crimson: generated $COUNT carmine symlinks in $TARGET_DIR"
