#!/usr/bin/env bash
# Self-healing, flock-guarded Spicetify sync & auto-repair script for hypr-sync.
set -euo pipefail

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export PATH="$HOME/.spicetify:$HOME/.local/bin:${PATH:-/usr/local/bin:/usr/bin:/bin}"

NO_RESTART=0
REPAIR_MODE=0

usage() {
    cat <<'EOF'
Usage: spicetify-sync.sh [--no-restart] [--repair]

Applies the active hypr-sync Spicetify theme cleanly using flock coalescing,
restarts Spotify only if it is already running (unless --no-restart is set),
and automatically falls back to `backup apply` / `restore backup apply` if
a Spotify or Spicetify update broke the patched state.

Options:
  --no-restart   Apply theme without restarting a running Spotify window
  --repair       Force backup/reapply self-healing flow
  -h, --help     Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --no-restart)
            NO_RESTART=1
            ;;
        --repair)
            REPAIR_MODE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

SPICETIFY_BIN=""
if command -v spicetify >/dev/null 2>&1; then
    SPICETIFY_BIN="$(command -v spicetify)"
elif [ -x "$HOME/.spicetify/spicetify" ]; then
    SPICETIFY_BIN="$HOME/.spicetify/spicetify"
elif [ -x "/usr/bin/spicetify" ]; then
    SPICETIFY_BIN="/usr/bin/spicetify"
fi

SPICE_CFG_DIR="$XDG_CONFIG_HOME/spicetify"
if [ -z "$SPICETIFY_BIN" ] || [ ! -d "$SPICE_CFG_DIR" ]; then
    exit 0
fi

STATE_DIR="$XDG_STATE_HOME/hypr-theme"
LOG_FILE="$STATE_DIR/spicetify.log"
mkdir -p "$STATE_DIR"

# Keep log bounded (~512 KiB)
if [ -f "$LOG_FILE" ]; then
    log_size="$(wc -c < "$LOG_FILE" 2>/dev/null || printf '0')"
    if [ "$log_size" -gt 524288 ]; then
        tmp_log="${LOG_FILE}.tmp.$$"
        tail -n 500 "$LOG_FILE" > "$tmp_log" 2>/dev/null || true
        mv -f "$tmp_log" "$LOG_FILE"
    fi
fi

log() {
    local msg="$1"
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '[%s] %s\n' "$ts" "$msg" >> "$LOG_FILE"
    if [ "$REPAIR_MODE" -eq 1 ] && [ -t 1 ]; then
        printf '[%s] %s\n' "$ts" "$msg"
    fi
}

run_spicetify() {
    local out rc line
    set +e
    out="$("$SPICETIFY_BIN" "$@" 2>&1)"
    rc=$?
    set -e
    if [ -n "$out" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] && log "spicetify: $line"
        done <<< "$out"
    fi
    return "$rc"
}

ini_get() {
    local file="$1"
    local key="$2"
    awk -F= -v k="$key" '
        /^[[:space:]]*[;#]/ || /^[[:space:]]*\[/ { next }
        {
            lhs = $1
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
            if (lhs == k) {
                val = substr($0, index($0, "=") + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
                print val
                exit
            }
        }
    ' "$file" 2>/dev/null || true
}

has_valid_backup() {
    [ -s "$XDG_STATE_HOME/spicetify/Backup/xpui.spa" ] || [ -s "$SPICE_CFG_DIR/Backup/xpui.spa" ]
}

UID_TAG="${USER:-$(id -un)}"
LOCK_FILE="/tmp/spicetify-sync-${UID_TAG}.lock"
PENDING_FILE="/tmp/spicetify-sync-${UID_TAG}.pending"

exec 9>"$LOCK_FILE"
if [ "$REPAIR_MODE" -eq 1 ]; then
    flock 9
else
    if ! flock -n 9; then
        if [ "$NO_RESTART" -eq 1 ]; then
            printf 'no-restart\n' >> "$PENDING_FILE"
        else
            printf 'restart\n' >> "$PENDING_FILE"
        fi
        # Re-check once in case the holder released between flock and writing pending
        if ! flock -n 9; then
            log "Sync already in progress; coalesced pending theme update."
            exit 0
        fi
    fi
fi

sync_once() {
    local pass_no_restart="$1"
    local xpui_cfg="$SPICE_CFG_DIR/config-xpui.ini"
    local color_ini="$SPICE_CFG_DIR/Themes/hypr-sync/color.ini"

    if [ ! -f "$xpui_cfg" ]; then
        log "Skipped: $xpui_cfg not found (run 'spicetify' once or launch Spotify)."
        return 0
    fi
    if [ ! -f "$color_ini" ]; then
        log "Skipped: $color_ini not found."
        return 0
    fi

    local cur_theme cur_scheme cur_replace cur_inject
    cur_theme="$(ini_get "$xpui_cfg" "current_theme")"
    cur_scheme="$(ini_get "$xpui_cfg" "color_scheme")"
    cur_replace="$(ini_get "$xpui_cfg" "replace_colors")"
    cur_inject="$(ini_get "$xpui_cfg" "inject_css")"

    if [ "$cur_theme" != "hypr-sync" ] || [ "$cur_scheme" != "hypr-sync" ] || [ "$cur_replace" != "1" ] || [ "$cur_inject" != "1" ]; then
        log "Configuring Spicetify for hypr-sync (preserving existing extensions & custom_apps)..."
        if ! run_spicetify config current_theme hypr-sync color_scheme hypr-sync replace_colors 1 inject_css 1; then
            log "ERROR: Failed to update Spicetify config-xpui.ini."
            return 1
        fi
    fi

    local spotify_path
    spotify_path="$(ini_get "$xpui_cfg" "spotify_path")"
    spotify_path="${spotify_path:-/opt/spotify}"
    spotify_path="${spotify_path%/}"

    if [ ! -d "$spotify_path" ]; then
        log "Skipped: Spotify directory '$spotify_path' does not exist."
        return 0
    fi

    if [ ! -w "$spotify_path" ] || { [ -d "$spotify_path/Apps" ] && [ ! -w "$spotify_path/Apps" ]; }; then
        log "ERROR: '$spotify_path' is not writable by '$UID_TAG'. Run: sudo ~/dotfiles/scripts/install-spicetify-hook.sh"
        return 1
    fi

    local is_running=0
    if pgrep -x spotify >/dev/null 2>&1; then
        is_running=1
    fi

    local -a restart_args=()
    if [ "$pass_no_restart" -eq 1 ] || [ "$is_running" -eq 0 ]; then
        restart_args=("--no-restart")
    fi

    local mode_desc="no-restart"
    if [ "${#restart_args[@]}" -eq 0 ]; then
        mode_desc="restart-running"
    fi

    if [ "$REPAIR_MODE" -eq 1 ]; then
        log "Running Spicetify --repair ($mode_desc)..."
        if run_spicetify "${restart_args[@]}" backup apply; then
            log "Repair succeeded via 'backup apply' ($mode_desc)."
            return 0
        fi
        if has_valid_backup; then
            log "WARNING: 'backup apply' failed; attempting 'restore backup apply'..."
            if run_spicetify "${restart_args[@]}" restore backup apply; then
                log "Repair succeeded via 'restore backup apply' ($mode_desc)."
                return 0
            fi
        fi
        log "ERROR: Spicetify repair failed. If Spotify updated ahead of Spicetify CLI, run: spicetify upgrade"
        return 1
    fi

    if run_spicetify -q "${restart_args[@]}" apply; then
        log "Applied hypr-sync theme ($mode_desc)."
        return 0
    fi

    log "WARNING: 'spicetify apply' failed; self-healing with 'backup apply'..."
    if run_spicetify "${restart_args[@]}" backup apply; then
        log "Self-heal succeeded via 'backup apply' ($mode_desc)."
        return 0
    fi

    if has_valid_backup; then
        log "WARNING: 'backup apply' failed; attempting 'restore backup apply'..."
        if run_spicetify "${restart_args[@]}" restore backup apply; then
            log "Self-heal succeeded via 'restore backup apply' ($mode_desc)."
            return 0
        fi
    fi

    log "ERROR: Self-heal failed. If Spotify updated ahead of Spicetify CLI, run: spicetify upgrade"
    return 1
}

pass_no_restart="$NO_RESTART"
final_rc=0

while true; do
    rm -f "$PENDING_FILE"
    if ! sync_once "$pass_no_restart"; then
        final_rc=1
    fi

    if [ "$REPAIR_MODE" -eq 0 ] && [ -f "$PENDING_FILE" ]; then
        if grep -qx 'restart' "$PENDING_FILE" 2>/dev/null; then
            pass_no_restart=0
        else
            pass_no_restart=1
        fi
        log "Processing coalesced theme change (no_restart=$pass_no_restart)..."
        continue
    fi
    break
done

exit "$final_rc"
