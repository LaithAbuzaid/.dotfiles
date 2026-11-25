#!/usr/bin/env bash
# Self-healing, flock-guarded Spicetify sync & auto-repair script for hypr-sync.
set -euo pipefail

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export PATH="$HOME/.spicetify:$HOME/.local/bin:${PATH:-/usr/local/bin:/usr/bin:/bin}"

NO_RESTART=0
REPAIR_MODE=0

usage() {
    cat <<'EOF'
Usage: spicetify-sync.sh [--no-restart] [--repair]

Applies the active hypr-sync Spicetify theme cleanly using flock coalescing,
gracefully restarts Spotify via Hyprland Lua exec_cmd if it was already running
(unless --no-restart is set), and automatically falls back to `backup apply` /
`restore backup apply` if a Spotify/Spicetify update broke the patched state.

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
    local out rc line clean_line
    set +e
    out="$("$SPICETIFY_BIN" "$@" 2>&1)"
    rc=$?
    set -e
    if [ -n "$out" ]; then
        while IFS= read -r line; do
            clean_line="${line##*$'\r'}"
            clean_line="${clean_line%"${clean_line##*[![:space:]]}"}"
            [ -n "$clean_line" ] && log "spicetify: $clean_line"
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

resolve_hypr_sig() {
    local runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    local hypr_base="$runtime_dir/hypr"
    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && [ -S "$hypr_base/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock" ]; then
        return 0
    fi
    [ -d "$hypr_base" ] || return 1
    local best="" best_mtime=0 dir mtime
    for dir in "$hypr_base"/*; do
        [ -S "$dir/.socket.sock" ] || continue
        mtime="$(stat -c '%Y' "$dir" 2>/dev/null || printf '0')"
        if [ "$mtime" -ge "$best_mtime" ]; then
            best_mtime="$mtime"
            best="$(basename "$dir")"
        fi
    done
    [ -n "$best" ] || return 1
    export HYPRLAND_INSTANCE_SIGNATURE="$best"
    return 0
}

get_main_spotify_pids() {
    local pid
    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        if [ -r "/proc/$pid/cmdline" ] && ! tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | grep -q '^--type='; then
            printf '%s\n' "$pid"
        fi
    done < <(pgrep -x spotify 2>/dev/null || true)
}

stop_spotify() {
    local -a main_pids=()
    mapfile -t main_pids < <(get_main_spotify_pids)

    if [ "${#main_pids[@]}" -gt 0 ]; then
        kill -TERM "${main_pids[@]}" 2>/dev/null || true
    else
        pkill -TERM -x spotify 2>/dev/null || true
    fi

    local i=0
    while [ "$i" -lt 40 ]; do
        if ! pgrep -x spotify >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
        i=$((i + 1))
    done

    if pgrep -x spotify >/dev/null 2>&1; then
        log "WARNING: Spotify did not exit within 4s after SIGTERM; forcing exit..."
        pkill -KILL -x spotify 2>/dev/null || true
        i=0
        while [ "$i" -lt 10 ]; do
            if ! pgrep -x spotify >/dev/null 2>&1; then
                break
            fi
            sleep 0.1
            i=$((i + 1))
        done
    fi

    if ! pgrep -x spotify >/dev/null 2>&1; then
        rm -f \
            "$XDG_CACHE_HOME/spotify/SingletonLock" \
            "$XDG_CACHE_HOME/spotify/SingletonCookie" \
            "$XDG_CACHE_HOME/spotify/SingletonSocket" 2>/dev/null || true
    fi
}

start_spotify() {
    local spotify_cmd=""
    if command -v spotify >/dev/null 2>&1; then
        spotify_cmd="$(command -v spotify)"
    elif [ -x /opt/spotify/spotify ]; then
        spotify_cmd="/opt/spotify/spotify"
    elif command -v spotify-launcher >/dev/null 2>&1; then
        spotify_cmd="$(command -v spotify-launcher)"
    fi

    if [ -z "$spotify_cmd" ]; then
        log "ERROR: Could not locate spotify executable to relaunch."
        return 1
    fi

    local launched=0
    if command -v hyprctl >/dev/null 2>&1 && resolve_hypr_sig; then
        local eval_out=""
        eval_out="$(hyprctl eval "hl.exec_cmd(\"${spotify_cmd}\")" 2>/dev/null || true)"
        if [ "$eval_out" = "ok" ]; then
            launched=1
        fi
    fi

    if [ "$launched" -eq 0 ]; then
        env -u EGL_PLATFORM setsid -f "$spotify_cmd" </dev/null >/dev/null 2>&1 || true
    fi

    local new_pid=""
    local i=0
    while [ "$i" -lt 27 ]; do
        new_pid="$(pgrep -x spotify 2>/dev/null | head -n1 || true)"
        if [ -n "$new_pid" ]; then
            log "Restarted Spotify cleanly (pid=$new_pid)."
            return 0
        fi
        sleep 0.15
        i=$((i + 1))
    done

    log "WARNING: Relaunched Spotify ($spotify_cmd) but no running process detected after 4s."
    return 1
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
    local mode_label="$1"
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

    # Always pass --no-restart to spicetify CLI; we manage graceful Hyprland restart ourselves.
    if [ "$REPAIR_MODE" -eq 1 ]; then
        log "Running Spicetify --repair ($mode_label)..."
        if run_spicetify --no-restart backup apply; then
            log "Repair succeeded via 'backup apply' ($mode_label)."
            return 0
        fi
        if has_valid_backup; then
            log "WARNING: 'backup apply' failed; attempting 'restore backup apply'..."
            if run_spicetify --no-restart restore backup apply; then
                log "Repair succeeded via 'restore backup apply' ($mode_label)."
                return 0
            fi
        fi
        log "ERROR: Spicetify repair failed. If Spotify updated ahead of Spicetify CLI, run: spicetify upgrade"
        return 1
    fi

    if run_spicetify -q --no-restart apply; then
        log "Applied hypr-sync theme ($mode_label)."
        return 0
    fi

    log "WARNING: 'spicetify apply' failed; self-healing with 'backup apply'..."
    if run_spicetify --no-restart backup apply; then
        log "Self-heal succeeded via 'backup apply' ($mode_label)."
        return 0
    fi

    if has_valid_backup; then
        log "WARNING: 'backup apply' failed; attempting 'restore backup apply'..."
        if run_spicetify --no-restart restore backup apply; then
            log "Self-heal succeeded via 'restore backup apply' ($mode_label)."
            return 0
        fi
    fi

    log "ERROR: Self-heal failed. If Spotify updated ahead of Spicetify CLI, run: spicetify upgrade"
    return 1
}

initial_running=0
if pgrep -x spotify >/dev/null 2>&1; then
    initial_running=1
fi

want_restart=0
if [ "$NO_RESTART" -eq 0 ] && [ "$initial_running" -eq 1 ]; then
    want_restart=1
fi

if [ "$want_restart" -eq 1 ]; then
    stop_spotify
fi

final_rc=0

while true; do
    rm -f "$PENDING_FILE"
    mode_label="no-restart"
    if [ "$want_restart" -eq 1 ]; then
        mode_label="restart-running"
    fi

    if ! sync_once "$mode_label"; then
        final_rc=1
    fi

    if [ "$REPAIR_MODE" -eq 0 ] && [ -f "$PENDING_FILE" ]; then
        if grep -qx 'restart' "$PENDING_FILE" 2>/dev/null && [ "$initial_running" -eq 1 ] && [ "$want_restart" -eq 0 ]; then
            want_restart=1
            stop_spotify
        fi
        log "Processing coalesced theme change (want_restart=$want_restart)..."
        continue
    fi
    break
done

if [ "$want_restart" -eq 1 ]; then
    start_spotify || true
fi

exit "$final_rc"
