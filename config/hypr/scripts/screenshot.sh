#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-region}"
COLORS_SH="$HOME/.config/hypr/themes/current/colors.sh"
if [ -r "$COLORS_SH" ]; then
    # shellcheck source=/dev/null
    . "$COLORS_SH"
fi

BG_BASE="${THEME_BG_BASE_BARE:-090708}"
BG_SURFACE="${THEME_BG_SURFACE_BARE:-110C0E}"
ACCENT_PRIMARY="${THEME_ACCENT_PRIMARY_BARE:-C81018}"

SLURP_ARGS=(-d -w 2 -b "#${BG_BASE}99" -c "#${ACCENT_PRIMARY}ff" -s "#00000000" -B "#${BG_SURFACE}cc")

if [ "$MODE" = "--print-slurp-args" ]; then
    printf '%s\n' "${SLURP_ARGS[*]}"
    exit 0
fi

DIR="$HOME/Pictures/Screenshots"
mkdir -p "$DIR"
OUT="$DIR/shot_$(date '+%Y%m%d_%H%M%S').png"

case "$MODE" in
    region)
        GEOM="$(slurp "${SLURP_ARGS[@]}" || true)"
        [ -n "$GEOM" ] || exit 0
        sleep 0.15
        grim -g "$GEOM" "$OUT"
        wl-copy < "$OUT"
        command -v notify-send >/dev/null 2>&1 && notify-send -a "Screenshot" -i "$OUT" "Region Captured" "Copied & saved to $(basename "$OUT")"
        ;;
    full)
        grim "$OUT"
        wl-copy < "$OUT"
        command -v notify-send >/dev/null 2>&1 && notify-send -a "Screenshot" -i "$OUT" "Screen Captured" "Copied & saved to $(basename "$OUT")"
        ;;
    annotate)
        GEOM="$(slurp "${SLURP_ARGS[@]}" || true)"
        [ -n "$GEOM" ] || exit 0
        sleep 0.15
        grim -g "$GEOM" - | swappy -f - -o "$OUT"
        if [ -f "$OUT" ]; then
            wl-copy < "$OUT"
            command -v notify-send >/dev/null 2>&1 && notify-send -a "Screenshot" -i "$OUT" "Annotated Screenshot" "Saved $(basename "$OUT")"
        fi
        ;;
    *)
        exit 1
        ;;
esac
