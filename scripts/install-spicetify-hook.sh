#!/usr/bin/env bash
# Portable, idempotent installer for the Spicetify pacman auto-repair hook.
# Ensures Spotify/Spicetify updates preserve /opt/spotify permissions and auto-reapply hypr-sync.
set -euo pipefail

HOOK_DIR="/etc/pacman.d/hooks"
HOOK_FILE="$HOOK_DIR/99-spicetify-auto.hook"
RUNNER_DIR="/usr/local/libexec"
RUNNER_FILE="$RUNNER_DIR/spicetify-pacman-hook.sh"
CONF_FILE="/etc/spicetify-auto-hook.conf"

UNINSTALL=0
TARGET_USER=""

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/install-spicetify-hook.sh [--uninstall] [USERNAME]

Installs an alpm PostTransaction pacman hook (/etc/pacman.d/hooks/99-spicetify-auto.hook)
and helper (/usr/local/libexec/spicetify-pacman-hook.sh) that automatically:
  1. Restores writable permissions on /opt/spotify and /opt/spotify/Apps
  2. Drops privileges to USERNAME and runs spicetify-sync.sh --repair --no-restart
whenever spotify, spotify-launcher, or spicetify-cli is installed or upgraded.

Options:
  --uninstall    Remove the pacman hook, helper script, and config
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

if [ "$UNINSTALL" -eq 1 ]; then
    rm -f "$HOOK_FILE" "$RUNNER_FILE" "$CONF_FILE"
    echo "Uninstalled Spicetify pacman auto-repair hook cleanly."
    exit 0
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

# 1. Write target user config (root-owned 0644)
install -d -m 0755 -o root -g root "$(dirname "$CONF_FILE")"
{
    printf 'TARGET_USER=%q\n' "$TARGET_USER"
    printf 'TARGET_HOME=%q\n' "$TARGET_HOME"
} > "$CONF_FILE"
chmod 0644 "$CONF_FILE"

# 2. Install privileged PostTransaction helper script
install -d -m 0755 -o root -g root "$RUNNER_DIR"
cat > "$RUNNER_FILE" <<'EOF'
#!/usr/bin/env bash
# Pacman PostTransaction helper: repair /opt/spotify permissions & re-apply Spicetify hypr-sync.
# Always exits 0 so pacman transactions are never aborted by Spicetify state.
set -u

CONF_FILE="/etc/spicetify-auto-hook.conf"
if [ ! -r "$CONF_FILE" ]; then
    exit 0
fi
# shellcheck source=/etc/spicetify-auto-hook.conf
source "$CONF_FILE"

if [ -z "${TARGET_USER:-}" ] || [ -z "${TARGET_HOME:-}" ]; then
    exit 0
fi

if [ -d /opt/spotify ]; then
    chmod a+wr /opt/spotify 2>/dev/null || true
    if [ -d /opt/spotify/Apps ]; then
        chmod -R a+wr /opt/spotify/Apps 2>/dev/null || true
    fi
fi

SYNC_SCRIPT="$TARGET_HOME/.config/hypr/scripts/spicetify-sync.sh"
if [ ! -x "$SYNC_SCRIPT" ]; then
    exit 0
fi

if [ ! -x "$TARGET_HOME/.spicetify/spicetify" ] && ! command -v spicetify >/dev/null 2>&1; then
    exit 0
fi

echo ":: Repairing Spicetify hypr-sync theme for $TARGET_USER..."
if ! runuser -u "$TARGET_USER" -- env \
    HOME="$TARGET_HOME" \
    XDG_CONFIG_HOME="$TARGET_HOME/.config" \
    XDG_STATE_HOME="$TARGET_HOME/.local/state" \
    XDG_DATA_HOME="$TARGET_HOME/.local/share" \
    XDG_CACHE_HOME="$TARGET_HOME/.cache" \
    PATH="$TARGET_HOME/.spicetify:$TARGET_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
    "$SYNC_SCRIPT" --repair --no-restart; then
    echo "warning: spicetify-sync.sh --repair reported an error (see $TARGET_HOME/.local/state/hypr-theme/spicetify.log)" >&2
fi

exit 0
EOF
chmod 0755 "$RUNNER_FILE"
chown root:root "$RUNNER_FILE"

# 3. Install pacman PostTransaction hook
install -d -m 0755 -o root -g root "$HOOK_DIR"
cat > "$HOOK_FILE" <<EOF
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = spotify
Target = spotify-launcher
Target = spicetify-cli

[Action]
Description = Repairing Spotify permissions and re-applying Spicetify hypr-sync theme...
When = PostTransaction
Exec = $RUNNER_FILE
EOF
chmod 0644 "$HOOK_FILE"
chown root:root "$HOOK_FILE"

# 4. Immediately apply permissions fix + verify repair once
"$RUNNER_FILE" || true

echo "Installed Spicetify pacman auto-repair hook for user '$TARGET_USER'."
echo "  Hook   : $HOOK_FILE"
echo "  Helper : $RUNNER_FILE"
echo "  Config : $CONF_FILE"
