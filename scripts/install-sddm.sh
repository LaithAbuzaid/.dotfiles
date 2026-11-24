#!/usr/bin/env bash
# Portable, idempotent installer for the dynamic Qt6 SDDM theme ("hypr-sync").
# Works on both CachyOS and Manjaro/Arch Linux without touching /boot or Limine.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SRC_THEME_DIR="$REPO_DIR/sddm/hypr-sync"
DEST_THEME_DIR="/usr/share/sddm/themes/hypr-sync"
SYNC_DIR="/var/lib/sddm-theme-sync"
DROPIN_FILE="/etc/sddm.conf.d/zz-hypr-sync.conf"
OLD_DROPIN_FILE="/etc/sddm.conf.d/99-hypr-sync.conf"
BACKUP_DIR="/var/backups/hypr-sync"

UNINSTALL=0
TARGET_USER=""

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/install-sddm.sh [--uninstall] [USERNAME]

Installs the dynamic Qt6 SDDM theme ("hypr-sync") and configures /var/lib/sddm-theme-sync/
so theme-switcher.sh and wallpaper-set.sh sync colors & wallpapers with zero sudo.

Options:
  --uninstall    Remove hypr-sync SDDM theme, drop-in, and sync directory cleanly
  -h, --help     Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall)
            UNINSTALL=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            TARGET_USER="$1"
            ;;
    esac
    shift
done

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "Error: Run this script with sudo (e.g., sudo $0 ${TARGET_USER:-$USER})." >&2
    exit 1
fi

if [ -z "$TARGET_USER" ]; then
    TARGET_USER="${SUDO_USER:-}"
fi
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
    echo "Error: Specify the target desktop username (e.g., sudo $0 ojo)." >&2
    exit 1
fi

if ! id "$TARGET_USER" >/dev/null 2>&1; then
    echo "Error: User '$TARGET_USER' does not exist." >&2
    exit 1
fi
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
if [ -z "$TARGET_HOME" ] || [ ! -d "$TARGET_HOME" ]; then
    echo "Error: Home directory for '$TARGET_USER' not found." >&2
    exit 1
fi

if [ "$UNINSTALL" -eq 1 ]; then
    rm -f "$DROPIN_FILE" "$OLD_DROPIN_FILE"
    rm -rf "$DEST_THEME_DIR" "$SYNC_DIR"
    if [ -d "$BACKUP_DIR" ]; then
        latest_bak="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'zz-hypr-sync.conf.*' | sort | tail -n1 || true)"
        if [ -n "$latest_bak" ]; then
            install -D -m 0644 -o root -g root "$latest_bak" "$DROPIN_FILE"
            echo "Restored previous $DROPIN_FILE from $latest_bak"
        fi
        latest_sddm_bak="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'sddm.conf.*' | sort | tail -n1 || true)"
        if [ -n "$latest_sddm_bak" ]; then
            install -D -m 0644 -o root -g root "$latest_sddm_bak" /etc/sddm.conf
            echo "Restored previous /etc/sddm.conf from $latest_sddm_bak"
        fi
    fi
    echo "Uninstalled hypr-sync SDDM theme cleanly."
    exit 0
fi

# 1. Verify Qt6 SDDM & JetBrainsMono Nerd Font dependencies
missing_deps=()
command -v sddm-greeter-qt6 >/dev/null 2>&1 || missing_deps+=("sddm")
[ -d /usr/lib/qt6/qml/QtQuick/Effects ] || [ -d /usr/lib64/qt6/qml/QtQuick/Effects ] || missing_deps+=("qt6-declarative")
[ -d /usr/lib/qt6/qml/QtQuick/Controls ] || [ -d /usr/lib64/qt6/qml/QtQuick/Controls ] || missing_deps+=("qt6-declarative")
if command -v fc-list >/dev/null 2>&1; then
    fc-list : family 2>/dev/null | grep -qi "JetBrainsMono Nerd Font" || missing_deps+=("ttf-jetbrains-mono-nerd")
fi

if [ "${#missing_deps[@]}" -gt 0 ]; then
    # Deduplicate missing packages
    uniq_deps="$(printf '%s\n' "${missing_deps[@]}" | sort -u | tr '\n' ' ')"
    echo "Error: Missing Qt6 SDDM / font dependencies." >&2
    echo "Install them first with:" >&2
    echo "  sudo pacman -S --needed sddm qt6-base qt6-declarative qt6-svg ttf-jetbrains-mono-nerd" >&2
    echo "(Detected missing: $uniq_deps)" >&2
    exit 1
fi

for f in metadata.desktop Main.qml theme.conf.default; do
    if [ ! -f "$SRC_THEME_DIR/$f" ]; then
        echo "Error: Missing theme source file: $SRC_THEME_DIR/$f" >&2
        exit 1
    fi
done

# 2. Install theme files into /usr/share/sddm/themes/hypr-sync/
install -d -m 0755 -o root -g root "$DEST_THEME_DIR"
install -m 0644 -o root -g root "$SRC_THEME_DIR/metadata.desktop" "$DEST_THEME_DIR/metadata.desktop"
install -m 0644 -o root -g root "$SRC_THEME_DIR/Main.qml" "$DEST_THEME_DIR/Main.qml"
install -m 0644 -o root -g root "$SRC_THEME_DIR/theme.conf.default" "$DEST_THEME_DIR/theme.conf.default"

# 3. Create /var/lib/sddm-theme-sync/ owned by TARGET_USER:sddm (world-readable 0755/0644)
SYNC_GRP="$TARGET_USER"
if getent group sddm >/dev/null 2>&1; then
    SYNC_GRP="sddm"
fi
install -d -m 0755 -o "$TARGET_USER" -g "$SYNC_GRP" "$SYNC_DIR"

if [ ! -s "$SYNC_DIR/theme.conf" ]; then
    install -m 0644 -o "$TARGET_USER" -g "$SYNC_GRP" "$SRC_THEME_DIR/theme.conf.default" "$SYNC_DIR/theme.conf"
fi

# 4. Symlink theme.conf -> /var/lib/sddm-theme-sync/theme.conf
rm -f "$DEST_THEME_DIR/theme.conf"
ln -s "$SYNC_DIR/theme.conf" "$DEST_THEME_DIR/theme.conf"

# 5. Back up existing SDDM drop-in / /etc/sddm.conf conflicts and write zz-hypr-sync.conf
install -d -m 0755 -o root -g root /etc/sddm.conf.d
rm -f "$OLD_DROPIN_FILE"
if [ -e "$DROPIN_FILE" ] || [ -L "$DROPIN_FILE" ]; then
    install -d -m 0755 -o root -g root "$BACKUP_DIR"
    cp -a "$DROPIN_FILE" "$BACKUP_DIR/zz-hypr-sync.conf.$(date +%Y%m%d-%H%M%S)"
fi
cat <<'EOF' > "$DROPIN_FILE"
[General]
InputMethod=

[Theme]
Current=hypr-sync
EOF
chmod 0644 "$DROPIN_FILE"

if [ -f /etc/sddm.conf ] && grep -Eq '^[[:space:]]*(InputMethod=|Current=|GreeterEnvironment=.*qtvirtualkeyboard)' /etc/sddm.conf; then
    install -d -m 0755 -o root -g root "$BACKUP_DIR"
    cp -a /etc/sddm.conf "$BACKUP_DIR/sddm.conf.$(date +%Y%m%d-%H%M%S)"
    sed -Ei 's/^([[:space:]]*(InputMethod=|Current=|GreeterEnvironment=.*qtvirtualkeyboard).*)/# disabled-by-hypr-sync: \1/' /etc/sddm.conf
fi

# 6. Populate /var/lib/sddm-theme-sync/ immediately from active user theme
SWITCHER="$TARGET_HOME/.config/hypr/scripts/theme-switcher.sh"
if [ -x "$SWITCHER" ]; then
    sudo -u "$TARGET_USER" env \
        HOME="$TARGET_HOME" \
        XDG_CONFIG_HOME="$TARGET_HOME/.config" \
        XDG_DATA_HOME="$TARGET_HOME/.local/share" \
        XDG_STATE_HOME="$TARGET_HOME/.local/state" \
        XDG_CACHE_HOME="$TARGET_HOME/.cache" \
        "$SWITCHER" --restore >/dev/null 2>&1 || true
fi

echo "Installed SDDM theme 'hypr-sync' for user '$TARGET_USER' (group '$SYNC_GRP')."
echo "  Theme dir : $DEST_THEME_DIR"
echo "  Sync dir  : $SYNC_DIR"
echo "  Drop-in   : $DROPIN_FILE"
echo "Preview test:"
echo "  sddm-greeter-qt6 --test-mode --theme $DEST_THEME_DIR"
