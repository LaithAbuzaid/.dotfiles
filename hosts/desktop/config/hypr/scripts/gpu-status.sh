#!/usr/bin/env bash
set -euo pipefail

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
STATE_FILE="$RUNTIME_DIR/hypr-gamemode.state"
if [ -r "$STATE_FILE" ] && IFS= read -r _gm_state < "$STATE_FILE" && [ "$_gm_state" = "1" ]; then
    printf '{"text":"󰢮 PAUSED","tooltip":"RTX 4060 · Polling paused in Game Mode (zero nvidia-smi calls)","class":"paused"}\n'
    exit 0
fi

if ! command -v nvidia-smi >/dev/null 2>&1; then
    exit 0
fi

RAW="$(nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | head -n1 || true)"
[ -n "$RAW" ] || exit 0

read -r UTIL TEMP_INT MEM_USED MEM_TOTAL USED_GIB TOTAL_GIB CLS < <(
    awk -F',' '{
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", $3)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", $4)
        if ($1 == "" || $2 == "" || $3 == "" || $4 == "") exit 1
        util = int($1 + 0.5)
        temp = int($2 + 0.5)
        used = int($3 + 0.5)
        tot  = int($4 + 0.5)
        cls  = (temp >= 85) ? "critical" : ((temp >= 80) ? "warning" : "normal")
        printf "%d %d %d %d %.1f %.1f %s\n", util, temp, used, tot, used / 1024.0, tot / 1024.0, cls
    }' <<< "$RAW" 2>/dev/null || true
)
[ -n "${UTIL:-}" ] || exit 0

jq -cn \
    --arg txt "󰢮 ${UTIL}% · ${TEMP_INT}°C" \
    --arg tip "RTX 4060 · Load: ${UTIL}% · Temp: ${TEMP_INT}°C"$'\n'"VRAM: ${MEM_USED} / ${MEM_TOTAL} MiB (${USED_GIB} / ${TOTAL_GIB} GiB)" \
    --arg cls "$CLS" \
    '{text: $txt, tooltip: $tip, class: $cls}'
