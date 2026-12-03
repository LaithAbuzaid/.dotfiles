#!/usr/bin/env bash
# ==============================================================================
# Standalone rmpc + mpd Restore Script (Portable across any Linux system)
# Zero Hyprland/Waybar dependencies; safe, idempotent, non-destructive.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

MUSIC_DIR_ARG=""
THEME="catppuccin-mocha"
DO_SYNC=1
DO_SYSTEMD=1
DRY_RUN=0

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$HOME/.dotfiles-mpd-rmpc-backup-$TIMESTAMP"
BACKUP_CREATED=0

WARNINGS=()
DEPLOYED_COUNT=0
UNCHANGED_COUNT=0

if [ -t 1 ]; then
    C_CYAN='\033[0;36m'
    C_GREEN='\033[0;32m'
    C_YELLOW='\033[0;33m'
    C_DIM='\033[0;90m'
    C_RESET='\033[0m'
else
    C_CYAN='' C_GREEN='' C_YELLOW='' C_DIM='' C_RESET=''
fi

log_info() { printf '%b[INFO]%b %s\n' "$C_CYAN" "$C_RESET" "$*"; }
log_ok()   { printf '%b[ OK ]%b %s\n' "$C_GREEN" "$C_RESET" "$*"; }
log_warn() { printf '%b[WARN]%b %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; WARNINGS+=("$*"); }
log_dry()  { printf '%b[DRY ]%b %s\n' "$C_DIM" "$C_RESET" "$*"; }

usage() {
    cat <<'EOF'
Usage: ./scripts/restore-mpd-rmpc.sh [OPTIONS]

Standalone rmpc + mpd restore (no Hyprland or Waybar required).

Options:
  --music-dir <path>  Set MPD music_directory (default: /home/ojo/Games_HDD1/MainMusicFolder/Music
                      if present, $MPD_MUSIC_DIR, or ~/Music)
  --theme <name>      Active rmpc theme from config/rmpc/themes/ (default: catppuccin-mocha)
  --no-sync           Skip running sync-playlists.sh after restore
  --no-systemd        Skip enabling/restarting systemd --user mpd.service
  --dry-run           Preview planned actions without modifying files or services
  -h, --help          Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --music-dir)
            if [ $# -lt 2 ]; then
                echo "Error: --music-dir requires a path argument." >&2
                exit 1
            fi
            MUSIC_DIR_ARG="$2"
            shift
            ;;
        --music-dir=*)
            MUSIC_DIR_ARG="${1#--music-dir=}"
            ;;
        --theme)
            if [ $# -lt 2 ]; then
                echo "Error: --theme requires a theme name." >&2
                exit 1
            fi
            THEME="$2"
            shift
            ;;
        --theme=*)
            THEME="${1#--theme=}"
            ;;
        --no-sync)
            DO_SYNC=0
            ;;
        --no-systemd)
            DO_SYSTEMD=0
            ;;
        --dry-run)
            DRY_RUN=1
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
    shift
done

if [ "${EUID:-$(id -u)}" -eq 0 ]; then
    echo "Error: Do not run restore-mpd-rmpc.sh as root or with sudo." >&2
    exit 1
fi

expand_home_prefix() {
    local p="$1"
    if [ "$p" = "~" ]; then
        printf '%s\n' "$HOME"
    elif [[ "$p" == "~/"* ]]; then
        printf '%s\n' "$HOME/${p#"~/"}"
    else
        printf '%s\n' "$p"
    fi
}

# Validate theme selection
THEME_DIR="$REPO_DIR/config/rmpc/themes"
SELECTED_THEME_FILE="$THEME_DIR/${THEME}.ron"
if [ ! -f "$SELECTED_THEME_FILE" ]; then
    echo "Error: Theme '$THEME' not found ($SELECTED_THEME_FILE)." >&2
    if [ -d "$THEME_DIR" ]; then
        echo "Available themes:" >&2
        find "$THEME_DIR" -maxdepth 1 -type f -name '*.ron' ! -name 'hypr-active.ron' -printf '  - %f\n' | sed 's/\.ron$//' | sort >&2
    fi
    exit 1
fi

# Resolve portable music directory
MAIN_PC_DEFAULT="/home/ojo/Games_HDD1/MainMusicFolder/Music"
HOME_MAIN_DEFAULT="$HOME/Games_HDD1/MainMusicFolder/Music"
if [ -n "$MUSIC_DIR_ARG" ]; then
    MUSIC_DIR="$(expand_home_prefix "$MUSIC_DIR_ARG")"
elif [ -n "${MPD_MUSIC_DIR:-}" ]; then
    MUSIC_DIR="$(expand_home_prefix "$MPD_MUSIC_DIR")"
elif [ -d "$HOME_MAIN_DEFAULT" ]; then
    MUSIC_DIR="$HOME_MAIN_DEFAULT"
elif [ -d "$MAIN_PC_DEFAULT" ]; then
    MUSIC_DIR="$MAIN_PC_DEFAULT"
else
    MUSIC_DIR="$HOME/Music"
fi

# Dependency check (warns only; does not abort)
check_dependencies() {
    local required=(mpd mpc rmpc python3)
    local recommended=(ffprobe curl jq)
    local missing_req=() missing_rec=() cmd

    for cmd in "${required[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || missing_req+=("$cmd")
    done
    for cmd in "${recommended[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || missing_rec+=("$cmd")
    done

    if [ "${#missing_req[@]}" -gt 0 ]; then
        log_warn "Missing required binaries: ${missing_req[*]} (Arch/CachyOS: sudo pacman -S --needed mpd mpc rmpc python)"
    fi
    if [ "${#missing_rec[@]}" -gt 0 ]; then
        log_warn "Missing optional binaries for embedded lyrics/helpers: ${missing_rec[*]} (Arch/CachyOS: sudo pacman -S --needed ffmpeg curl jq)"
    fi
}

backup_target() {
    local dst="$1"
    local rel
    if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
        return 0
    fi
    if [[ "$dst" == "$HOME/"* ]]; then
        rel="${dst#"$HOME/"}"
    else
        rel="${dst#/}"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Backup existing file: $dst -> $BACKUP_DIR/$rel"
        return 0
    fi
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -a "$dst" "$BACKUP_DIR/$rel"
    BACKUP_CREATED=1
}

deploy_file_exact() {
    local src="$1"
    local dst="$2"
    local mode="${3:-0644}"

    if [ ! -f "$src" ]; then
        log_warn "Missing source file: $src"
        return 0
    fi

    if [ -f "$dst" ] && [ ! -L "$dst" ] && cmp -s "$src" "$dst"; then
        UNCHANGED_COUNT=$((UNCHANGED_COUNT + 1))
        if [ "$DRY_RUN" -eq 0 ]; then
            chmod "$mode" "$dst"
        fi
        return 0
    fi

    if [ -e "$dst" ] || [ -L "$dst" ]; then
        backup_target "$dst"
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Deploy $dst (mode $mode)"
    else
        mkdir -p "$(dirname "$dst")"
        install -m "$mode" "$src" "$dst"
        log_ok "Installed $dst"
    fi
    DEPLOYED_COUNT=$((DEPLOYED_COUNT + 1))
}

TMP_STAGE="$(mktemp -d)"
cleanup() {
    rm -rf "$TMP_STAGE"
}
trap cleanup EXIT

log_info "Starting standalone rmpc + mpd restore (music_dir=$MUSIC_DIR, theme=$THEME, dry_run=$DRY_RUN)"
check_dependencies

# Render configs in temp staging area (never mutating repo files)
MPD_SRC="$REPO_DIR/hosts/desktop/config/mpd/mpd.conf"
if [ ! -f "$MPD_SRC" ]; then
    MPD_SRC="$REPO_DIR/config/mpd/mpd.conf"
fi

python3 - "$MPD_SRC" "$TMP_STAGE/mpd.conf" "$HOME" "$MUSIC_DIR" <<'PY'
import re
import sys
from pathlib import Path

src, dst, home_dir, music_dir = sys.argv[1:5]
text = Path(src).read_text(encoding="utf-8")
text = text.replace("__HOME__", home_dir)
escaped_music = music_dir.replace("\\", "\\\\").replace('"', '\\"')
if re.search(r'^\s*music_directory\s+"[^"]*"', text, re.MULTILINE):
    text = re.sub(
        r'^\s*music_directory\s+"[^"]*"',
        f'music_directory     "{escaped_music}"',
        text,
        count=1,
        flags=re.MULTILINE,
    )
else:
    text = f'music_directory     "{escaped_music}"\n' + text
Path(dst).write_text(text, encoding="utf-8")
PY

python3 - "$REPO_DIR/config/rmpc/config.ron" "$TMP_STAGE/config.ron" "$HOME" <<'PY'
import sys
from pathlib import Path

src, dst, home_dir = sys.argv[1:4]
text = Path(src).read_text(encoding="utf-8").replace("__HOME__", home_dir)
Path(dst).write_text(text, encoding="utf-8")
PY

for script_name in sync-playlists.sh fetch-lyrics.sh; do
    python3 - "$REPO_DIR/config/rmpc/scripts/$script_name" "$TMP_STAGE/$script_name" "$HOME" "$MUSIC_DIR" <<'PY'
import sys
from pathlib import Path

src, dst, home_dir, music_dir = sys.argv[1:5]
text = (
    Path(src)
    .read_text(encoding="utf-8")
    .replace("__HOME__", home_dir)
    .replace("__MUSIC_DIR__", music_dir)
)
Path(dst).write_text(text, encoding="utf-8")
PY
done

# Render systemd user drop-in for mpd.service
AFTER_UNITS="pipewire-pulse.service"
if command -v findmnt >/dev/null 2>&1 && command -v systemd-escape >/dev/null 2>&1 && [ -e "$MUSIC_DIR" ]; then
    MOUNT_TARGET="$(findmnt -no TARGET -T "$MUSIC_DIR" 2>/dev/null || true)"
    case "$MOUNT_TARGET" in
        ""|"/"|"/home"|"/tmp") ;;
        *)
            MOUNT_UNIT="$(systemd-escape --path --suffix=mount "$MOUNT_TARGET" 2>/dev/null || true)"
            if [ -n "$MOUNT_UNIT" ]; then
                AFTER_UNITS="$AFTER_UNITS $MOUNT_UNIT"
            fi
            ;;
    esac
fi
cat > "$TMP_STAGE/mpd-override.conf" <<EOF
[Unit]
After=$AFTER_UNITS
Wants=pipewire-pulse.service
EOF

CFG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"

# Deploy rendered configs & scripts
deploy_file_exact "$TMP_STAGE/mpd.conf" "$CFG_HOME/mpd/mpd.conf" "0644"
deploy_file_exact "$TMP_STAGE/mpd-override.conf" "$CFG_HOME/systemd/user/mpd.service.d/override.conf" "0644"
deploy_file_exact "$TMP_STAGE/config.ron" "$CFG_HOME/rmpc/config.ron" "0644"
deploy_file_exact "$TMP_STAGE/sync-playlists.sh" "$CFG_HOME/rmpc/scripts/sync-playlists.sh" "0755"
deploy_file_exact "$TMP_STAGE/fetch-lyrics.sh" "$CFG_HOME/rmpc/scripts/fetch-lyrics.sh" "0755"
deploy_file_exact "$REPO_DIR/config/rmpc/scripts/rmpc-play-shuffled.sh" "$CFG_HOME/rmpc/scripts/rmpc-play-shuffled.sh" "0755"

# Deploy all theme files + chosen active fallback theme
while IFS= read -r -d '' theme_file; do
    base="$(basename "$theme_file")"
    [ "$base" = "hypr-active.ron" ] && continue
    deploy_file_exact "$theme_file" "$CFG_HOME/rmpc/themes/$base" "0644"
done < <(find "$THEME_DIR" -maxdepth 1 -type f -name '*.ron' -print0 | sort -z)

deploy_file_exact "$SELECTED_THEME_FILE" "$CFG_HOME/rmpc/themes/hypr-active.ron" "0644"

# Ensure runtime directories exist
REQUIRED_DIRS=(
    "$CFG_HOME/mpd/playlists"
    "$DATA_HOME/mpd/playlists"
    "$STATE_HOME/mpd"
    "$DATA_HOME/rmpc/lyrics"
    "$CACHE_HOME/rmpc"
)
if [ "$DRY_RUN" -eq 1 ]; then
    log_dry "Would create MPD/rmpc directories under $CFG_HOME, $DATA_HOME, $STATE_HOME, $CACHE_HOME"
else
    mkdir -p "${REQUIRED_DIRS[@]}"
    log_ok "Verified required MPD & rmpc directories"
fi

# Enable/restart systemd --user mpd service if available
if [ "$DO_SYSTEMD" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would enable and restart systemd --user mpd.service (if available)"
    elif command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
        if systemctl --user list-unit-files mpd.service >/dev/null 2>&1; then
            systemctl --user disable --now mpd.socket >/dev/null 2>&1 || true
            systemctl --user daemon-reload >/dev/null 2>&1 || true
            systemctl --user enable mpd.service >/dev/null 2>&1 || true
            if systemctl --user restart mpd.service >/dev/null 2>&1; then
                log_ok "Enabled and restarted systemd --user mpd.service"
            else
                log_warn "Enabled mpd.service, but restart failed (check mpd.conf or start mpd manually)."
            fi
        else
            log_warn "systemd --user mpd.service unit not found; start mpd manually when ready."
        fi
    else
        log_info "No active systemd --user session detected; skipping mpd.service setup."
    fi
fi

# Optionally sync folder-based playlists if target subfolders exist
if [ "$DO_SYNC" -eq 1 ]; then
    if [ -d "$MUSIC_DIR/Calm" ] || [ -d "$MUSIC_DIR/Headrape" ] || [ -d "$MUSIC_DIR/JapaneseSongs" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would run $CFG_HOME/rmpc/scripts/sync-playlists.sh --music-dir '$MUSIC_DIR'"
        elif command -v python3 >/dev/null 2>&1; then
            if "$CFG_HOME/rmpc/scripts/sync-playlists.sh" --music-dir "$MUSIC_DIR" --playlist-dir "$DATA_HOME/mpd/playlists"; then
                log_ok "Synchronized folder playlists in $DATA_HOME/mpd/playlists"
            else
                log_warn "sync-playlists.sh reported a non-zero exit status."
            fi
        fi
    else
        log_info "No Calm/Headrape/JapaneseSongs subfolders in $MUSIC_DIR yet; skipped initial playlist sync."
    fi
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$BACKUP_CREATED" -eq 0 ] && [ -d "$BACKUP_DIR" ]; then
    rmdir "$BACKUP_DIR" 2>/dev/null || true
fi

echo ""
echo "Standalone rmpc + mpd restore summary:"
echo "  Music directory : $MUSIC_DIR"
echo "  Active theme    : $THEME (-> $CFG_HOME/rmpc/themes/hypr-active.ron)"
echo "  Installed/upd.  : $DEPLOYED_COUNT"
echo "  Unchanged       : $UNCHANGED_COUNT"
[ "$BACKUP_CREATED" -eq 1 ] && echo "  Backup dir      : $BACKUP_DIR"
if [ "${#WARNINGS[@]}" -gt 0 ]; then
    echo "  Warnings (${#WARNINGS[@]}):"
    for w in "${WARNINGS[@]}"; do
        echo "    - $w"
    done
fi
echo ""
echo "Launch rmpc anytime cleanly with: rmpc"
