#!/usr/bin/env bash
# Generates pre-cached Papirus-Dark folder color variants under ~/.local/share/icons/
# so theme switching only flips the icon theme name in <5ms with zero symlink churn.
set -euo pipefail

SRC_BASE="/usr/share/icons/Papirus"
ICONS_BASE="${ICONS_BASE:-$HOME/.local/share/icons}"

DEFAULT_VARIANTS=(
    "Papirus-Dark-Crimson:carmine:Blood Crimson (Carmine) folders for Noir Obsidian"
    "Papirus-Dark-Violet:violet:Violet folders for Catppuccin Mocha & Abyssal Void"
    "Papirus-Dark-Grey:grey:Neutral Grey folders for Ashen Monochrome"
    "Papirus-Dark-Teal:teal:Emerald-Teal folders for Nature Green"
    "Papirus-Dark-Cyan:cyan:Electric Cyan folders for Cyberpunk Neon"
)

VARIANTS=()

usage() {
    cat <<'EOF'
Usage: generate-papirus-themes.sh [--variant <ThemeName:papirus-color>]...

Generates deduplicated Papirus-Dark folder variants under $HOME/.local/share/icons/
and builds gtk-update-icon-cache for instant theme switching.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --variant)
            [ $# -ge 2 ] || { echo "Error: --variant requires <ThemeName:color>" >&2; exit 1; }
            VARIANTS+=("$2")
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ "${#VARIANTS[@]}" -eq 0 ]; then
    VARIANTS=("${DEFAULT_VARIANTS[@]}")
fi

if [ ! -d "$SRC_BASE" ]; then
    echo "Error: $SRC_BASE not found. Install 'papirus-icon-theme' first." >&2
    exit 1
fi

mkdir -p "$ICONS_BASE"

python3 - "$SRC_BASE" "$ICONS_BASE" "${VARIANTS[@]}" <<'PY'
import os
import subprocess
import sys

src_base = sys.argv[1]
icons_base = sys.argv[2]
specs = sys.argv[3:]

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

index_template = """[Icon Theme]
Name={theme_name}
Comment={comment}
Inherits=Papirus-Dark,breeze-dark,hicolor
Example=folder
FollowsColorScheme=true

Directories=22x22/places,24x24/places,32x32/places,48x48/places,64x64/places,96x96/places,128x128/places
ScaledDirectories=22x22@2x/places,24x24@2x/places,32x32@2x/places,48x48@2x/places,64x64@2x/places

[22x22/places]
Context=Places
Size=22
Type=Fixed

[24x24/places]
Context=Places
Size=24
Type=Fixed

[32x32/places]
Context=Places
Size=32
Type=Fixed

[48x48/places]
Context=Places
Size=48
Type=Fixed

[64x64/places]
Context=Places
Size=64
Type=Fixed

[96x96/places]
Context=Places
Size=96
Type=Fixed

[128x128/places]
Context=Places
Size=128
Type=Scalable
MinSize=128
MaxSize=512

[22x22@2x/places]
Context=Places
Size=22
Scale=2
Type=Fixed

[24x24@2x/places]
Context=Places
Size=24
Scale=2
Type=Fixed

[32x32@2x/places]
Context=Places
Size=32
Scale=2
Type=Fixed

[48x48@2x/places]
Context=Places
Size=48
Scale=2
Type=Fixed

[64x64@2x/places]
Context=Places
Size=64
Scale=2
Type=Fixed
"""

has_cache_cmd = any(
    os.access(os.path.join(p, "gtk-update-icon-cache"), os.X_OK)
    for p in os.environ.get("PATH", "").split(os.pathsep)
    if p
)

for spec in specs:
    parts = spec.split(":", 2)
    if len(parts) < 2 or not parts[0] or not parts[1]:
        print(f"Error: invalid variant spec '{spec}' (expected Name:color)", file=sys.stderr)
        sys.exit(1)
    theme_name = parts[0]
    color = parts[1]
    comment = parts[2] if len(parts) == 3 and parts[2] else f"Papirus-Dark with {color} folders"

    target_dir = os.path.join(icons_base, theme_name)
    os.makedirs(target_dir, exist_ok=True)
    comment_line = comment if comment.startswith("Papirus-Dark") else f"Papirus-Dark with {comment}"
    with open(os.path.join(target_dir, "index.theme"), "w", encoding="utf-8") as f:
        f.write(index_template.format(theme_name=theme_name, comment=comment_line))

    created = 0
    for dest_sz, src_sz in size_map.items():
        src_places = os.path.join(src_base, src_sz, "places")
        dest_places = os.path.join(target_dir, dest_sz, "places")
        if not os.path.isdir(src_places):
            continue
        os.makedirs(dest_places, exist_ok=True)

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
                colored = os.path.join(src_places, base.replace("-blue", f"-{color}", 1))
                if os.path.exists(colored):
                    os.symlink(colored, os.path.join(dest_places, name))
                    created += 1

    if created == 0:
        print(f"Error: generated 0 symlinks for {theme_name} (color={color})", file=sys.stderr)
        sys.exit(1)

    if has_cache_cmd:
        subprocess.run(
            ["gtk-update-icon-cache", "-f", "-t", target_dir],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )

    print(f"{theme_name} ({color}): generated {created} symlinks in {target_dir}")
PY
