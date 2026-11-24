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
ORIG_BACKUP_DIR="$BACKUP_DIR/original"

UNINSTALL=0
TARGET_USER=""

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/install-sddm.sh [--uninstall] [USERNAME]

Installs the dynamic Qt6 SDDM theme ("hypr-sync"), archives conflicting legacy SDDM
configs into /var/backups/hypr-sync/, writes /etc/sddm.conf.d/zz-hypr-sync.conf, and
configures /var/lib/sddm-theme-sync/ so theme-switcher.sh and wallpaper-set.sh sync
colors and downscaled wallpapers with zero sudo.

Options:
  --uninstall    Remove hypr-sync SDDM theme, drop-in, and sync directory, and restore backups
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

    restore_src=""
    if [ -d "$ORIG_BACKUP_DIR" ]; then
        restore_src="$ORIG_BACKUP_DIR"
    elif [ -d "$BACKUP_DIR" ]; then
        restore_src="$(find "$BACKUP_DIR" -maxdepth 1 -type d -name 'snapshot-*' | sort | tail -n1 || true)"
    fi

    if [ -n "$restore_src" ]; then
        if [ -f "$restore_src/sddm.conf" ]; then
            install -D -m 0644 -o root -g root "$restore_src/sddm.conf" /etc/sddm.conf
            echo "Restored /etc/sddm.conf from $restore_src/sddm.conf"
        fi
        if [ -d "$restore_src/sddm.conf.d" ]; then
            install -d -m 0755 -o root -g root /etc/sddm.conf.d
            while IFS= read -r -d '' bak_conf; do
                base_name="$(basename "$bak_conf")"
                install -D -m 0644 -o root -g root "$bak_conf" "/etc/sddm.conf.d/$base_name"
                echo "Restored /etc/sddm.conf.d/$base_name from $bak_conf"
            done < <(find "$restore_src/sddm.conf.d" -maxdepth 1 -type f -name '*.conf' -print0)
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
    if [ -z "$(fc-list : family 2>/dev/null | grep -i "JetBrainsMono Nerd Font" || true)" ]; then
        missing_deps+=("ttf-jetbrains-mono-nerd")
    fi
fi

if [ "${#missing_deps[@]}" -gt 0 ]; then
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

# 5. Archive & purge legacy /etc/sddm.conf and conflicting /etc/sddm.conf.d/*.conf
install -d -m 0755 -o root -g root /etc/sddm.conf.d

legacy_dropins=()
while IFS= read -r -d '' cfg; do
    if [ "$(basename "$cfg")" != "zz-hypr-sync.conf" ]; then
        legacy_dropins+=("$cfg")
    fi
done < <(find /etc/sddm.conf.d -maxdepth 1 \( -type f -o -type l \) -name '*.conf' -print0)

has_legacy=0
if [ -e /etc/sddm.conf ] || [ -L /etc/sddm.conf ] || [ "${#legacy_dropins[@]}" -gt 0 ]; then
    has_legacy=1
fi

if [ ! -d "$ORIG_BACKUP_DIR" ]; then
    install -d -m 0755 -o root -g root "$ORIG_BACKUP_DIR"
    if [ -e /etc/sddm.conf ] || [ -L /etc/sddm.conf ]; then
        cp -a /etc/sddm.conf "$ORIG_BACKUP_DIR/sddm.conf"
    fi
    if [ "${#legacy_dropins[@]}" -gt 0 ]; then
        install -d -m 0755 -o root -g root "$ORIG_BACKUP_DIR/sddm.conf.d"
        for cfg in "${legacy_dropins[@]}"; do
            cp -a "$cfg" "$ORIG_BACKUP_DIR/sddm.conf.d/$(basename "$cfg")"
        done
    fi
fi

if [ "$has_legacy" -eq 1 ]; then
    snap_dir="$BACKUP_DIR/snapshot-$(date +%Y%m%d-%H%M%S)"
    install -d -m 0755 -o root -g root "$snap_dir"
    if [ -e /etc/sddm.conf ] || [ -L /etc/sddm.conf ]; then
        cp -a /etc/sddm.conf "$snap_dir/sddm.conf"
    fi
    if [ "${#legacy_dropins[@]}" -gt 0 ]; then
        install -d -m 0755 -o root -g root "$snap_dir/sddm.conf.d"
        for cfg in "${legacy_dropins[@]}"; do
            cp -a "$cfg" "$snap_dir/sddm.conf.d/$(basename "$cfg")"
        done
    fi
    echo "Archived legacy SDDM configs to $snap_dir"
fi

rm -f /etc/sddm.conf "$OLD_DROPIN_FILE"
for cfg in "${legacy_dropins[@]}"; do
    rm -f "$cfg"
done

# 6. Write ONE authoritative drop-in overriding /usr/lib/sddm/sddm.conf.d/*
# Prefer X11 for SDDM greeter when Xorg is present to avoid kwin_wayland teardown hangs
# and empty GreeterEnvironment/QT_IM_MODULE side-effects while still launching Wayland sessions.
if [ -x /usr/bin/X ]; then
    DISPLAY_SERVER="x11"
    GREETER_ENV="QT_IM_MODULE=compose,QT_VIRTUALKEYBOARD_DESKTOP_DISABLE=1"
else
    DISPLAY_SERVER="wayland"
    GREETER_ENV="QT_WAYLAND_SHELL_INTEGRATION=layer-shell,QT_IM_MODULE=compose,QT_VIRTUALKEYBOARD_DESKTOP_DISABLE=1"
fi

CURSOR_THEME=""
for candidate in macOS capitaine-cursors breeze_cursors Adwaita; do
    if [ -d "/usr/share/icons/$candidate/cursors" ]; then
        CURSOR_THEME="$candidate"
        break
    fi
done

{
    printf '[General]\n'
    printf 'DisplayServer=%s\n' "$DISPLAY_SERVER"
    printf 'InputMethod=compose\n'
    printf 'GreeterEnvironment=%s\n' "$GREETER_ENV"
    printf 'Numlock=on\n'
    printf '\n'
    printf '[Theme]\n'
    printf 'Current=hypr-sync\n'
    if [ -n "$CURSOR_THEME" ]; then
        printf 'CursorTheme=%s\n' "$CURSOR_THEME"
    fi
} > "$DROPIN_FILE"
chmod 0644 "$DROPIN_FILE"

# 7. Populate /var/lib/sddm-theme-sync/ immediately from active user theme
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
echo "  Theme dir     : $DEST_THEME_DIR"
echo "  Sync dir      : $SYNC_DIR"
echo "  Drop-in       : $DROPIN_FILE (DisplayServer=$DISPLAY_SERVER${CURSOR_THEME:+, CursorTheme=$CURSOR_THEME})"
if [ -d /usr/share/sddm/themes/silent ]; then
    echo "Note: Unused legacy theme /usr/share/sddm/themes/silent is still present on disk (disabled in config)."
fi
echo "Preview test:"
echo "  sddm-greeter-qt6 --test-mode --theme $DEST_THEME_DIR"
