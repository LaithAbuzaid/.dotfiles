#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-region}"
DIR="$HOME/Pictures/Screenshots"
mkdir -p "$DIR"
OUT="$DIR/shot_$(date '+%Y%m%d_%H%M%S').png"

SLURP_ARGS=(-d -b '#09070899' -c '#C81018ff' -s '#C8101822' -B '#110C0Ecc')

case "$MODE" in
    region)
        GEOM="$(slurp "${SLURP_ARGS[@]}" || true)"
        [ -n "$GEOM" ] || exit 0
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
