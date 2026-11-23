#!/usr/bin/env bash
# Idempotently installs the macOS XCursors theme (ful1e5/apple_cursor v2.0.1)
# and links it into ~/.icons without committing 21 MB of cursor binaries to Git.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

CURSOR_URL="https://github.com/ful1e5/apple_cursor/releases/download/v2.0.1/macOS.tar.xz"
ICONS_SHARE="$HOME/.local/share/icons"
ICONS_DOT="$HOME/.icons"
DEFAULT_THEME_SRC="$REPO_DIR/local/icons/default/index.theme"

mkdir -p "$ICONS_SHARE" "$ICONS_DOT/default"

if [ -d "$ICONS_SHARE/macOS/cursors" ]; then
    echo "macOS cursor theme already installed at $ICONS_SHARE/macOS"
else
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    ARCHIVE="$TMP_DIR/macOS.tar.xz"
    echo "Downloading macOS cursor theme (v2.0.1)..."
    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --connect-timeout 15 --max-time 120 "$CURSOR_URL" -o "$ARCHIVE"; then
            if tar -xf "$ARCHIVE" -C "$ICONS_SHARE" && [ -d "$ICONS_SHARE/macOS/cursors" ]; then
                echo "Installed macOS cursor theme to $ICONS_SHARE/macOS"
            else
                echo "Warning: Failed to extract macOS cursor archive; continuing without cursor theme." >&2
            fi
        else
            echo "Warning: Could not download macOS cursor theme (offline or unreachable); continuing." >&2
        fi
    else
        echo "Warning: 'curl' not found; skipping macOS cursor download." >&2
    fi
fi

if [ -d "$ICONS_SHARE/macOS" ]; then
    if [ -L "$ICONS_DOT/macOS" ] || [ ! -e "$ICONS_DOT/macOS" ]; then
        ln -sfn "$ICONS_SHARE/macOS" "$ICONS_DOT/macOS"
        echo "Linked $ICONS_DOT/macOS -> $ICONS_SHARE/macOS"
    else
        echo "Note: $ICONS_DOT/macOS exists as a non-symlink directory; leaving untouched."
    fi
fi

if [ -f "$DEFAULT_THEME_SRC" ]; then
    install -m 0644 "$DEFAULT_THEME_SRC" "$ICONS_DOT/default/index.theme"
    echo "Installed $ICONS_DOT/default/index.theme"
fi
