#!/usr/bin/env bash
# ==============================================================================
# Noir Obsidian & Blood Crimson — Idempotent Dotfiles Restore Script
# Target OS: Manjaro / Arch Linux + Hyprland (0.56.2+ Lua config)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$SCRIPT_DIR"

MODE="all"
SKIP_PACKAGES=0
DRY_RUN=0
PROFILE=""

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
USER_BACKUP_DIR="$HOME/.dotfiles-backup-$TIMESTAMP"
SYS_BACKUP_DIR="/etc/dotfiles-backup-$TIMESTAMP"
USER_BACKUP_CREATED=0
SYS_BACKUP_CREATED=0

WARNINGS=()
DEPLOYED_COUNT=0
UNCHANGED_COUNT=0

# Colors for terminal output
if [ -t 1 ]; then
    C_RED='\033[0;31m'
    C_BRED='\033[1;31m'
    C_GREEN='\033[0;32m'
    C_YELLOW='\033[0;33m'
    C_DIM='\033[0;90m'
    C_RESET='\033[0m'
else
    C_RED='' C_BRED='' C_GREEN='' C_YELLOW='' C_DIM='' C_RESET=''
fi

usage() {
    cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Options:
  --all            Install packages, user configs/themes, and system configs (default)
  --user-only      Deploy only user configs, themes, wallpapers, icons, and app styles (no sudo)
  --system-only    Deploy only system configs (/etc, SDDM theme) and enable systemd units (uses sudo)
  --mpd-rmpc       Run standalone rmpc + mpd restore (forwards flags like --music-dir, --theme)
  --profile <name> Overlay machine-specific configs from hosts/<name>/ (e.g. desktop)
  --skip-packages  Skip pacman/AUR package and VSCodium extension installations
  --dry-run        Print planned actions without modifying any files or running privileged commands
  -h, --help       Show this help message
EOF
}

RUN_MPD_RMPC=0
FORWARD_ARGS=()
for arg in "$@"; do
    if [ "$arg" = "--mpd-rmpc" ]; then
        RUN_MPD_RMPC=1
    else
        FORWARD_ARGS+=("$arg")
    fi
done
if [ "$RUN_MPD_RMPC" -eq 1 ]; then
    exec "$REPO_DIR/scripts/restore-mpd-rmpc.sh" "${FORWARD_ARGS[@]}"
fi

log_info()  { printf '%b[INFO]%b %s\n' "$C_BRED" "$C_RESET" "$*"; }
log_ok()    { printf '%b[ OK ]%b %s\n' "$C_GREEN" "$C_RESET" "$*"; }
log_warn()  { printf '%b[WARN]%b %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; WARNINGS+=("$*"); }
log_dry()   { printf '%b[DRY ]%b %s\n' "$C_DIM" "$C_RESET" "$*"; }
log_step()  { printf '\n%b==> %s%b\n' "$C_BRED" "$*" "$C_RESET"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --all)
            MODE="all"
            ;;
        --user-only)
            MODE="user-only"
            ;;
        --system-only)
            MODE="system-only"
            ;;
        --skip-packages)
            SKIP_PACKAGES=1
            ;;
        --profile)
            if [ $# -lt 2 ]; then
                echo "Error: --profile requires a profile name (e.g. --profile desktop)" >&2
                exit 1
            fi
            PROFILE="$2"
            shift
            ;;
        --profile=*)
            PROFILE="${1#--profile=}"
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
    echo "Error: Do not run install.sh directly as root or with sudo." >&2
    echo "Run as your regular user; the script elevates via sudo only for system steps." >&2
    exit 1
fi

if [ -n "$PROFILE" ] && [ ! -d "$REPO_DIR/hosts/$PROFILE" ]; then
    echo "Error: Unknown profile '$PROFILE' (missing $REPO_DIR/hosts/$PROFILE)." >&2
    if [ -d "$REPO_DIR/hosts" ]; then
        echo "Available profiles: $(find "$REPO_DIR/hosts" -mindepth 1 -maxdepth 1 -type d -printf '%f ' 2>/dev/null || true)" >&2
    fi
    exit 1
fi

# Resolve a repo source path to hosts/<profile>/<rel> if an override exists.
resolve_profile_source() {
    local src="$1"
    if [ -n "$PROFILE" ] && [[ "$src" == "$REPO_DIR/"* ]]; then
        local rel="${src#"$REPO_DIR/"}"
        local override="$REPO_DIR/hosts/$PROFILE/$rel"
        if [ -f "$override" ]; then
            printf '%s\n' "$override"
            return 0
        fi
    fi
    printf '%s\n' "$src"
}

run_cmd() {
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "$*"
    else
        "$@"
    fi
}

backup_user_target() {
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
        log_dry "Backup user file: $dst -> $USER_BACKUP_DIR/$rel"
        return 0
    fi
    mkdir -p "$USER_BACKUP_DIR/$(dirname "$rel")"
    cp -a "$dst" "$USER_BACKUP_DIR/$rel"
    USER_BACKUP_CREATED=1
}

backup_system_target() {
    local dst="$1"
    local rel="${dst#/}"
    if ! sudo test -e "$dst" && ! sudo test -L "$dst"; then
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Backup system file: $dst -> $SYS_BACKUP_DIR/$rel"
        return 0
    fi
    sudo mkdir -p "$SYS_BACKUP_DIR/$(dirname "$rel")"
    sudo cp -a "$dst" "$SYS_BACKUP_DIR/$rel"
    SYS_BACKUP_CREATED=1
}

# Deploy a user file, substituting __HOME__ -> $HOME in text files.
# Skips copy when destination already matches byte-for-byte.
deploy_file() {
    local src
    src="$(resolve_profile_source "$1")"
    local dst="$2"
    local mode="${3:-}"
    local rendered_tmp=""
    local src_to_cmp="$src"

    if [ ! -f "$src" ]; then
        log_warn "Missing source file: $src"
        return 0
    fi

    if grep -qI '__HOME__' "$src" 2>/dev/null; then
        rendered_tmp="$(mktemp)"
        python3 - "$src" "$HOME" "$rendered_tmp" <<'PY'
import sys
with open(sys.argv[1], "rb") as f:
    data = f.read().replace(b"__HOME__", sys.argv[2].encode("utf-8"))
with open(sys.argv[3], "wb") as f:
    f.write(data)
PY
        src_to_cmp="$rendered_tmp"
    fi

    if [ -z "$mode" ]; then
        if [ -x "$src" ]; then
            mode="0755"
        else
            mode="0644"
        fi
    fi

    if [ -f "$dst" ] && [ ! -L "$dst" ] && cmp -s "$src_to_cmp" "$dst"; then
        UNCHANGED_COUNT=$((UNCHANGED_COUNT + 1))
        if [ "$DRY_RUN" -eq 0 ]; then
            chmod "$mode" "$dst"
        fi
    else
        if [ -e "$dst" ] || [ -L "$dst" ]; then
            backup_user_target "$dst"
        fi
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Deploy $src -> $dst (mode $mode)"
        else
            mkdir -p "$(dirname "$dst")"
            install -m "$mode" "$src_to_cmp" "$dst"
            log_ok "Installed $dst"
        fi
        DEPLOYED_COUNT=$((DEPLOYED_COUNT + 1))
    fi

    if [ -n "$rendered_tmp" ] && [ -f "$rendered_tmp" ]; then
        rm -f "$rendered_tmp"
    fi
}

deploy_tree() {
    local src_dir="$1"
    local dst_dir="$2"
    local f rel
    if [ ! -d "$src_dir" ]; then
        log_warn "Missing source directory: $src_dir"
        return 0
    fi
    while IFS= read -r -d '' f; do
        rel="${f#"$src_dir/"}"
        deploy_file "$f" "$dst_dir/$rel"
    done < <(find "$src_dir" -type f -print0 | sort -z)
}

deploy_system_file() {
    local src
    src="$(resolve_profile_source "$1")"
    local dst="$2"
    local mode="${3:-0644}"

    if [ ! -f "$src" ]; then
        log_warn "Missing system source file: $src"
        return 0
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Deploy system file (root:root $mode): $src -> $dst"
        return 0
    fi

    if sudo test -f "$dst" && ! sudo test -L "$dst" && sudo cmp -s "$src" "$dst"; then
        UNCHANGED_COUNT=$((UNCHANGED_COUNT + 1))
        sudo chmod "$mode" "$dst"
        return 0
    fi

    if sudo test -e "$dst" || sudo test -L "$dst"; then
        backup_system_target "$dst"
    fi

    sudo install -D -m "$mode" -o root -g root "$src" "$dst"
    log_ok "Installed system file $dst"
    DEPLOYED_COUNT=$((DEPLOYED_COUNT + 1))
}

# ------------------------------------------------------------------------------
# Phase 1: Packages (Repo + AUR)
# ------------------------------------------------------------------------------
install_packages() {
    log_step "Phase 1: Installing official & AUR packages"

    if ! command -v pacman >/dev/null 2>&1; then
        log_warn "pacman not found; skipping package installation."
        return 0
    fi

    local combined_list available_pkgs to_install=() missing_pkgs=() pkg
    combined_list="$(
        cat "$REPO_DIR/packages/pkglist-repo.txt" "$REPO_DIR/packages/pkglist-rice-runtime.txt" \
        | sed 's/#.*//; /^[[:space:]]*$/d' | sort -u
    )"

    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would verify and install $(printf '%s\n' "$combined_list" | wc -l) official repo packages via pacman -S --needed"
        if [ -s "$REPO_DIR/packages/pkglist-aur.txt" ]; then
            log_dry "Would install $(wc -l < "$REPO_DIR/packages/pkglist-aur.txt") AUR packages via yay/paru"
        fi
        return 0
    fi

    available_pkgs="$(pacman -Slq)"
    while IFS= read -r pkg; do
        [ -n "$pkg" ] || continue
        if printf '%s\n' "$available_pkgs" | grep -qxF "$pkg"; then
            to_install+=("$pkg")
        else
            missing_pkgs+=("$pkg")
        fi
    done <<< "$combined_list"

    if [ "${#missing_pkgs[@]}" -gt 0 ]; then
        log_warn "Unavailable in current pacman sync DB (skipped): ${missing_pkgs[*]}"
    fi

    if [ "${#to_install[@]}" -gt 0 ]; then
        sudo pacman -Sy --needed --noconfirm "${to_install[@]}"
        log_ok "Official repository packages synced (${#to_install[@]} checked)."
    fi

    # Install AUR packages
    if [ ! -s "$REPO_DIR/packages/pkglist-aur.txt" ]; then
        return 0
    fi

    local aur_helper=""
    if command -v yay >/dev/null 2>&1; then
        aur_helper="yay"
    elif command -v paru >/dev/null 2>&1; then
        aur_helper="paru"
    else
        log_info "No AUR helper found; bootstrapping yay-bin..."
        sudo pacman -S --needed --noconfirm base-devel git
        local tmp_yay
        tmp_yay="$(mktemp -d)"
        if git clone --depth 1 https://aur.archlinux.org/yay-bin.git "$tmp_yay/yay-bin"; then
            (cd "$tmp_yay/yay-bin" && makepkg -si --noconfirm)
            aur_helper="yay"
        else
            log_warn "Failed to clone yay-bin; skipping AUR packages."
        fi
        rm -rf "$tmp_yay"
    fi

    if [ -n "$aur_helper" ]; then
        while IFS= read -r pkg; do
            pkg="${pkg%%#*}"
            pkg="${pkg// /}"
            [ -n "$pkg" ] || continue
            if pacman -Qq "$pkg" >/dev/null 2>&1; then
                continue
            fi
            if ! "$aur_helper" -S --needed --noconfirm "$pkg"; then
                log_warn "AUR package failed to install (continuing): $pkg"
            fi
        done < "$REPO_DIR/packages/pkglist-aur.txt"
    fi
}

# ------------------------------------------------------------------------------
# Phase 2: User Configs, Themes, Icons, Apps
# ------------------------------------------------------------------------------
install_firefox_theme() {
    local base profile_dir found=0
    for base in "$HOME/.config/mozilla/firefox" "$HOME/.mozilla/firefox"; do
        [ -d "$base" ] || continue
        for profile_dir in "$base"/*.default-release; do
            [ -d "$profile_dir" ] || continue
            found=1
            log_info "Configuring Firefox theme in $profile_dir"
            deploy_file "$REPO_DIR/config/firefox/user.js" "$profile_dir/user.js"
            deploy_file "$REPO_DIR/config/firefox/chrome/hypr-colors.css" "$profile_dir/chrome/hypr-colors.css"
            deploy_file "$REPO_DIR/config/firefox/chrome/userChrome.css" "$profile_dir/chrome/userChrome.css"
            deploy_file "$REPO_DIR/config/firefox/chrome/userContent.css" "$profile_dir/chrome/userContent.css"
        done
    done
    if [ "$found" -eq 0 ]; then
        log_warn "No Firefox *.default-release profile found yet. Launch Firefox once, then re-run ./install.sh --user-only."
    fi
}

install_obsidian_snippet() {
    local vaults=()
    local obs_cfg="$HOME/.config/obsidian/obsidian.json"

    if [ -f "$obs_cfg" ] && command -v python3 >/dev/null 2>&1; then
        while IFS= read -r vpath; do
            [ -n "$vpath" ] && vaults+=("$vpath")
        done < <(
            python3 - "$obs_cfg" <<'PY'
import json, os, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    for info in data.get("vaults", {}).values():
        p = info.get("path")
        if p and os.path.isdir(p):
            print(p)
except Exception:
    pass
PY
        )
    fi

    if [ "${#vaults[@]}" -eq 0 ] && [ -d "$HOME/Documents/Obsidian Vault" ]; then
        vaults+=("$HOME/Documents/Obsidian Vault")
    fi

    if [ "${#vaults[@]}" -eq 0 ]; then
        log_warn "No Obsidian vault found. Copy config/obsidian/hypr-theme.css to <Vault>/.obsidian/snippets/ after creating a vault."
        return 0
    fi

    local v
    for v in "${vaults[@]}"; do
        deploy_file "$REPO_DIR/config/obsidian/hypr-theme.css" "$v/.obsidian/snippets/hypr-theme.css"
    done
}

install_vscodium_extensions() {
    if [ "$SKIP_PACKAGES" -eq 1 ]; then
        return 0
    fi
    if ! command -v codium >/dev/null 2>&1; then
        log_warn "codium not installed; skipping VSCodium extension restore."
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would install missing VSCodium extensions from packages/vscodium-extensions.txt"
        return 0
    fi

    local installed_exts ext
    installed_exts="$(codium --list-extensions 2>/dev/null || true)"
    while IFS= read -r ext; do
        [ -n "$ext" ] || continue
        if printf '%s\n' "$installed_exts" | grep -qxF "$ext"; then
            continue
        fi
        if ! codium --install-extension "$ext" --force >/dev/null 2>&1; then
            log_warn "Failed to install VSCodium extension: $ext"
        else
            log_ok "Installed VSCodium extension: $ext"
        fi
    done < "$REPO_DIR/packages/vscodium-extensions.txt"
}

apply_spicetify_theme() {
    local spicetify_bin=""
    if command -v spicetify >/dev/null 2>&1; then
        spicetify_bin="$(command -v spicetify)"
    elif [ -x "$HOME/.spicetify/spicetify" ]; then
        spicetify_bin="$HOME/.spicetify/spicetify"
    fi

    if [ -z "$spicetify_bin" ]; then
        log_warn "Spicetify CLI not installed; skipping hypr-sync Spicetify setup."
        return 0
    fi

    if [ ! -d "/opt/spotify" ] && ! command -v spotify-launcher >/dev/null 2>&1; then
        log_warn "Spotify not installed; skipping hypr-sync Spicetify setup."
        return 0
    fi

    if [ ! -f "$HOME/.config/spotify/prefs" ]; then
        log_warn "~/.config/spotify/prefs not ready yet. Launch Spotify & log in once, then run: ~/.config/hypr/scripts/spicetify-sync.sh --repair"
        return 0
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would apply Spicetify hypr-sync theme via ~/.config/hypr/scripts/spicetify-sync.sh --no-restart"
        return 0
    fi

    local sync_script="$HOME/.config/hypr/scripts/spicetify-sync.sh"
    if [ -x "$sync_script" ]; then
        if "$sync_script" --no-restart >/dev/null 2>&1; then
            log_ok "Applied Spicetify hypr-sync theme"
        else
            log_warn "Spicetify sync failed (ensure /opt/spotify permissions allow Spicetify or run 'sudo ~/dotfiles/scripts/install-spicetify-hook.sh')."
        fi
    fi
}

apply_gsettings_and_flatpak() {
    if command -v gsettings >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would apply org.gnome.desktop.interface gsettings (adw-gtk3-dark, Papirus-Dark-Crimson, macOS, JetBrainsMono Nerd Font 10, prefer-dark)"
        elif gsettings get org.gnome.desktop.interface gtk-theme >/dev/null 2>&1; then
            gsettings set org.gnome.desktop.interface gtk-theme 'adw-gtk3-dark'
            gsettings set org.gnome.desktop.interface icon-theme 'Papirus-Dark-Crimson'
            gsettings set org.gnome.desktop.interface cursor-theme 'macOS'
            gsettings set org.gnome.desktop.interface cursor-size 24
            gsettings set org.gnome.desktop.interface font-name 'JetBrainsMono Nerd Font  10'
            gsettings set org.gnome.desktop.interface monospace-font-name 'JetBrainsMono Nerd Font  10'
            gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
            log_ok "Applied GTK/GNOME gsettings"
        else
            log_warn "No active D-Bus session for gsettings; GTK settings.ini still applies inside Hyprland."
        fi
    fi

    if command -v flatpak >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would apply flatpak override --user for GTK3/GTK4/Hypr theme files & GTK_THEME=adw-gtk3-dark"
        else
            flatpak override --user \
                --filesystem=xdg-config/gtk-3.0:ro \
                --filesystem=xdg-config/gtk-4.0:ro \
                --filesystem=xdg-config/hypr/themes/current:ro \
                --env=GTK_THEME=adw-gtk3-dark
            log_ok "Applied Flatpak user GTK theme overrides"
        fi
    fi
}

deploy_profile_extras() {
    [ -n "$PROFILE" ] || return 0
    local prof_cfg="$REPO_DIR/hosts/$PROFILE/config"
    if [ -d "$prof_cfg" ]; then
        local f rel dst
        while IFS= read -r -d '' f; do
            rel="${f#"$prof_cfg/"}"
            if [ -f "$REPO_DIR/config/$rel" ]; then
                continue
            fi
            case "$rel" in
                zsh/.zshrc)        dst="$HOME/.zshrc" ;;
                gtk-2.0/.gtkrc-2.0) dst="$HOME/.gtkrc-2.0" ;;
                *)                 dst="$HOME/.config/$rel" ;;
            esac
            deploy_file "$f" "$dst"
        done < <(find "$prof_cfg" -type f -print0 | sort -z)
    fi
}

build_and_install_rust_tools() {
    local panel_dir="$REPO_DIR/tools/hypr-panel"
    local panel_bin="$HOME/.local/bin/hypr-panel"
    local panel_ctl_bin="$HOME/.local/bin/hypr-panel-ctl"
    local panel_unit_src="$REPO_DIR/config/systemd/user/hypr-panel.service"
    local panel_unit_dst="$HOME/.config/systemd/user/hypr-panel.service"

    local daemon_dir="$REPO_DIR/tools/hypr-daemon"
    local daemon_bin="$HOME/.local/bin/hypr-daemon"
    local daemon_unit_src="$REPO_DIR/config/systemd/user/hypr-daemon.service"
    local daemon_unit_dst="$HOME/.config/systemd/user/hypr-daemon.service"

    deploy_file "$panel_unit_src" "$panel_unit_dst"
    deploy_file "$daemon_unit_src" "$daemon_unit_dst"

    if [ "$DRY_RUN" -eq 0 ] && command -v systemctl >/dev/null 2>&1; then
        systemctl --user disable --now hypr-media.service hypr-gamemode.service >/dev/null 2>&1 || true
        rm -f \
            "$HOME/.config/systemd/user/hypr-media.service" \
            "$HOME/.config/systemd/user/hypr-gamemode.service" \
            "$HOME/.local/bin/hypr-media" \
            "$HOME/.local/bin/hypr-gamemode"
    fi

    if ! command -v cargo >/dev/null 2>&1; then
        log_info "Skipping hypr-panel / hypr-daemon builds (requires rust/cargo; see README.md)."
        return 0
    fi

    if [ -d "$panel_dir" ] && pkg-config --exists gtk4 gtk4-layer-shell-0 libpulse 2>/dev/null; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would build tools/hypr-panel (--release), install hypr-panel + hypr-panel-ctl, and enable hypr-panel.service"
        else
            local needs_panel=0
            if [ ! -x "$panel_bin" ] || [ ! -x "$panel_ctl_bin" ] || [ "$panel_dir/Cargo.toml" -nt "$panel_bin" ]; then
                needs_panel=1
            elif find "$panel_dir/daemon/src" "$panel_dir/ctl/src" -type f -newer "$panel_bin" 2>/dev/null | grep -q .; then
                needs_panel=1
            fi

            if [ "$needs_panel" -eq 1 ]; then
                log_info "Building hypr-panel & hypr-panel-ctl (native Rust GTK4 + PulseAudio daemon & zero-GTK client)..."
                if (cd "$panel_dir" && cargo build --release >/dev/null); then
                    install -Dm755 "$panel_dir/target/release/hypr-panel" "$panel_bin"
                    install -Dm755 "$panel_dir/target/release/hypr-panel-ctl" "$panel_ctl_bin"
                    log_ok "Installed $panel_bin and $panel_ctl_bin"
                else
                    log_warn "cargo build failed for hypr-panel (continuing)."
                fi
            else
                UNCHANGED_COUNT=$((UNCHANGED_COUNT + 1))
            fi

            if command -v systemctl >/dev/null 2>&1 && [ -x "$panel_bin" ]; then
                systemctl --user daemon-reload >/dev/null 2>&1 || true
                systemctl --user enable --now hypr-panel.service >/dev/null 2>&1 \
                    || systemctl --user enable hypr-panel.service >/dev/null 2>&1 \
                    || true
            fi
        fi
    else
        log_info "Skipping hypr-panel build (requires gtk4, gtk4-layer-shell, libpulse; see README.md)."
    fi

    if [ -d "$daemon_dir" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would build tools/hypr-daemon (--release), install hypr-daemon, and enable hypr-daemon.service"
        else
            local needs_daemon=0
            if [ ! -x "$daemon_bin" ] || [ "$daemon_dir/Cargo.toml" -nt "$daemon_bin" ]; then
                needs_daemon=1
            elif find "$daemon_dir/src" -type f -newer "$daemon_bin" 2>/dev/null | grep -q .; then
                needs_daemon=1
            fi

            if [ "$needs_daemon" -eq 1 ]; then
                log_info "Building hypr-daemon (Game Mode, NVML GPU stream, empty-workspace submap)..."
                if (cd "$daemon_dir" && cargo build --release >/dev/null); then
                    install -Dm755 "$daemon_dir/target/release/hypr-daemon" "$daemon_bin"
                    log_ok "Installed $daemon_bin"
                else
                    log_warn "cargo build failed for hypr-daemon (continuing)."
                fi
            else
                UNCHANGED_COUNT=$((UNCHANGED_COUNT + 1))
            fi

            if command -v systemctl >/dev/null 2>&1 && [ -x "$daemon_bin" ]; then
                systemctl --user daemon-reload >/dev/null 2>&1 || true
                systemctl --user enable --now hypr-daemon.service >/dev/null 2>&1 \
                    || systemctl --user enable hypr-daemon.service >/dev/null 2>&1 \
                    || true
            fi
        fi
    fi
}

install_user_configs() {
    log_step "Phase 2: Deploying user configs, themes, wallpapers & icons"

    # Hyprland & Wayland stack
    deploy_tree "$REPO_DIR/config/hypr" "$HOME/.config/hypr"
    deploy_profile_extras
    if [ "$DRY_RUN" -eq 0 ] && [ -d "$HOME/.config/hypr/scripts" ]; then
        chmod +x "$HOME/.config/hypr/scripts/"*.sh "$HOME/.config/hypr/scripts/"*.py 2>/dev/null || true
    fi
    deploy_tree "$REPO_DIR/config/waybar" "$HOME/.config/waybar"
    deploy_tree "$REPO_DIR/config/rofi" "$HOME/.config/rofi"
    deploy_tree "$REPO_DIR/config/mako" "$HOME/.config/mako"
    deploy_tree "$REPO_DIR/config/swayosd" "$HOME/.config/swayosd"
    deploy_tree "$REPO_DIR/config/xdg-desktop-portal" "$HOME/.config/xdg-desktop-portal"

    # Unified toolkits & KDE/Dolphin
    deploy_tree "$REPO_DIR/config/gtk-3.0" "$HOME/.config/gtk-3.0"
    deploy_tree "$REPO_DIR/config/gtk-4.0" "$HOME/.config/gtk-4.0"
    deploy_file "$REPO_DIR/config/gtk-2.0/.gtkrc-2.0" "$HOME/.gtkrc-2.0"
    deploy_tree "$REPO_DIR/config/xsettingsd" "$HOME/.config/xsettingsd"
    deploy_tree "$REPO_DIR/config/qt5ct" "$HOME/.config/qt5ct"
    deploy_tree "$REPO_DIR/config/qt6ct" "$HOME/.config/qt6ct"
    deploy_file "$REPO_DIR/config/kdeglobals" "$HOME/.config/kdeglobals"
    deploy_file "$REPO_DIR/config/dolphinrc" "$HOME/.config/dolphinrc"

    # Terminal, Shell & CLI
    deploy_tree "$REPO_DIR/config/kitty" "$HOME/.config/kitty"
    deploy_file "$REPO_DIR/config/zsh/.zshrc" "$HOME/.zshrc"
    deploy_file "$REPO_DIR/config/starship.toml" "$HOME/.config/starship.toml"
    deploy_tree "$REPO_DIR/config/fastfetch" "$HOME/.config/fastfetch"
    deploy_tree "$REPO_DIR/config/btop" "$HOME/.config/btop"
    deploy_tree "$REPO_DIR/config/rmpc" "$HOME/.config/rmpc"
    if [ "$DRY_RUN" -eq 0 ] && [ -d "$HOME/.config/rmpc/scripts" ]; then
        chmod +x "$HOME/.config/rmpc/scripts/"*.sh 2>/dev/null || true
    fi
    deploy_file "$REPO_DIR/config/mpd/mpd.conf" "$HOME/.config/mpd/mpd.conf"
    deploy_tree "$REPO_DIR/config/systemd/user/mpd.service.d" "$HOME/.config/systemd/user/mpd.service.d"
    deploy_file "$REPO_DIR/config/systemd/user/easyeffects.service" "$HOME/.config/systemd/user/easyeffects.service"
    deploy_tree "$REPO_DIR/config/hypr-gamemode" "$HOME/.config/hypr-gamemode"
    if [ "$DRY_RUN" -eq 0 ]; then
        mkdir -p \
            "$HOME/.config/mpd/playlists" \
            "$HOME/.local/share/mpd/playlists" \
            "$HOME/.local/state/mpd" \
            "$HOME/.local/share/rmpc/lyrics" \
            "$HOME/.cache/rmpc"
    fi

    # Desktop apps
    deploy_file "$REPO_DIR/config/VSCodium/User/settings.json" "$HOME/.config/VSCodium/User/settings.json"
    deploy_file "$REPO_DIR/config/codium-flags.conf" "$HOME/.config/codium-flags.conf"
    deploy_tree "$REPO_DIR/config/spicetify" "$HOME/.config/spicetify"

    # Local share & desktop entries
    deploy_file "$REPO_DIR/local/share/color-schemes/NoirCrimson.colors" "$HOME/.local/share/color-schemes/NoirCrimson.colors"
    deploy_file "$REPO_DIR/local/share/color-schemes/HyprActiveTheme.colors" "$HOME/.local/share/color-schemes/HyprActiveTheme.colors"
    deploy_file "$REPO_DIR/local/share/kxmlgui5/dolphin/dolphinui.rc" "$HOME/.local/share/kxmlgui5/dolphin/dolphinui.rc"
    deploy_file "$REPO_DIR/local/share/user-places.xbel" "$HOME/.local/share/user-places.xbel"
    deploy_file "$REPO_DIR/local/share/applications/hyprland-cheatsheet.desktop" "$HOME/.local/share/applications/hyprland-cheatsheet.desktop"
    deploy_file "$REPO_DIR/local/share/applications/antigravity.desktop" "$HOME/.local/share/applications/antigravity.desktop"

    if [ "$DRY_RUN" -eq 0 ] && command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database "$HOME/.local/share/applications" >/dev/null 2>&1 || true
    fi

    # Wallpapers
    deploy_tree "$REPO_DIR/wallpapers" "$HOME/Desktop/Wallpaper"
    if [ "$DRY_RUN" -eq 0 ] && command -v python3 >/dev/null 2>&1 && [ -x "$HOME/.config/hypr/scripts/wallpaper-picker.sh" ]; then
        "$HOME/.config/hypr/scripts/wallpaper-picker.sh" --thumbs-only >/dev/null 2>&1 || true
    fi

    # Pre-cache Papirus folder icon variants & macOS cursor
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would run scripts/generate-papirus-themes.sh"
        log_dry "Would run scripts/install-macos-cursor.sh"
    else
        if [ -d "/usr/share/icons/Papirus" ]; then
            "$REPO_DIR/scripts/generate-papirus-themes.sh"
        else
            log_warn "/usr/share/icons/Papirus not found (install papirus-icon-theme); skipped Papirus variant generation."
        fi
        "$REPO_DIR/scripts/install-macos-cursor.sh"
    fi

    # Initialize Multi-Theme Switcher state & rendered current/ tokens
    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would initialize theme engine with noir-obsidian-crimson (--init)"
    elif [ -x "$HOME/.config/hypr/scripts/theme-switcher.sh" ]; then
        "$HOME/.config/hypr/scripts/theme-switcher.sh" --init noir-obsidian-crimson >/dev/null 2>&1 || true
        log_ok "Initialized Multi-Theme Switcher (noir-obsidian-crimson)"
    fi

    apply_gsettings_and_flatpak
    install_firefox_theme
    install_obsidian_snippet
    install_vscodium_extensions
    apply_spicetify_theme
    build_and_install_rust_tools

    # User services & KDE menu cache
    if [ "$DRY_RUN" -eq 0 ]; then
        if command -v easyeffects >/dev/null 2>&1; then
            rm -f "$HOME/.config/autostart/com.github.wwmm.easyeffects.desktop"
        fi
        if command -v systemctl >/dev/null 2>&1; then
            systemctl --user disable --now mpd.socket >/dev/null 2>&1 || true
            systemctl --user daemon-reload >/dev/null 2>&1 || true
            systemctl --user enable --now mpd.service >/dev/null 2>&1 \
                || systemctl --user enable mpd.service >/dev/null 2>&1 \
                || true
            if command -v easyeffects >/dev/null 2>&1; then
                systemctl --user enable --now easyeffects.service >/dev/null 2>&1 \
                    || systemctl --user enable easyeffects.service >/dev/null 2>&1 \
                    || true
            fi
        fi
        if command -v kbuildsycoca6 >/dev/null 2>&1; then
            XDG_MENU_PREFIX=plasma- kbuildsycoca6 >/dev/null 2>&1 || true
        fi
    else
        if command -v easyeffects >/dev/null 2>&1; then
            log_dry "Would remove ~/.config/autostart/com.github.wwmm.easyeffects.desktop and enable/start user mpd.service and easyeffects.service, and refresh kbuildsycoca6"
        else
            log_dry "Would enable/start user mpd.service and refresh kbuildsycoca6"
        fi
    fi
}

# ------------------------------------------------------------------------------
# Phase 3: System Configs, SDDM Theme & Power/ZRAM/Journald Optimizations
# ------------------------------------------------------------------------------
install_system_configs() {
    log_step "Phase 3: Deploying system configs & hardware optimizations (sudo)"

    if [ "$DRY_RUN" -eq 0 ]; then
        sudo -v
    else
        log_dry "Would authenticate with sudo"
    fi

    # Deploy all system/etc/* files
    local f rel
    while IFS= read -r -d '' f; do
        rel="${f#"$REPO_DIR/system"}"
        if [ "$PROFILE" = "desktop" ] && [ "$rel" = "/etc/tlp.d/99-laith-power.conf" ]; then
            log_info "Skipping laptop TLP config for desktop profile: $rel"
            continue
        fi
        deploy_system_file "$f" "$rel" "0644"
    done < <(find "$REPO_DIR/system/etc" -type f -print0 | sort -z)

    # SDDM Astronaut theme + Noir Crimson custom config & background
    local sddm_theme_dir="/usr/share/sddm/themes/sddm-astronaut-theme"
    if [ ! -d "$sddm_theme_dir" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            log_dry "Would clone sddm-astronaut-theme into $sddm_theme_dir"
        else
            if command -v git >/dev/null 2>&1; then
                sudo mkdir -p /usr/share/sddm/themes
                sudo git clone --depth 1 https://github.com/Keyitdev/sddm-astronaut-theme.git "$sddm_theme_dir"
                sudo rm -rf "$sddm_theme_dir/.git"
                log_ok "Installed sddm-astronaut-theme base repository"
            else
                log_warn "git not installed; cannot clone sddm-astronaut-theme."
            fi
        fi
    fi

    deploy_system_file \
        "$REPO_DIR/system/usr/share/sddm/themes/sddm-astronaut-theme/metadata.desktop" \
        "$sddm_theme_dir/metadata.desktop" "0644"
    deploy_system_file \
        "$REPO_DIR/system/usr/share/sddm/themes/sddm-astronaut-theme/Themes/noir_crimson.conf" \
        "$sddm_theme_dir/Themes/noir_crimson.conf" "0644"
    deploy_system_file \
        "$REPO_DIR/wallpapers/noir-obsidian-crimson/Bloody sky and a girl.jpeg" \
        "$sddm_theme_dir/Backgrounds/noir_crimson.jpg" "0644"

    if [ "$DRY_RUN" -eq 1 ]; then
        log_dry "Would run: sudo sysctl --system && sudo systemctl daemon-reload"
        if [ "$PROFILE" = "desktop" ]; then
            log_dry "Would enable sddm, systemd-oomd, fstrim.timer, paccache.timer, bluetooth, input-remapper (skipping laptop tlp for desktop profile)"
        else
            log_dry "Would mask power-profiles-daemon (if installed) and enable sddm, tlp, systemd-oomd, fstrim.timer, paccache.timer, bluetooth"
        fi
    else
        sudo sysctl --system >/dev/null 2>&1 || true
        sudo systemctl daemon-reload

        if [ "$PROFILE" != "desktop" ] && systemctl list-unit-files power-profiles-daemon.service >/dev/null 2>&1; then
            sudo systemctl disable --now power-profiles-daemon.service >/dev/null 2>&1 || true
            sudo systemctl mask power-profiles-daemon.service >/dev/null 2>&1 || true
        fi

        local unit units=(sddm.service systemd-oomd.service fstrim.timer paccache.timer bluetooth.service)
        if [ "$PROFILE" = "desktop" ]; then
            units+=(input-remapper.service)
        else
            units+=(tlp.service)
        fi
        for unit in "${units[@]}"; do
            if systemctl list-unit-files "$unit" >/dev/null 2>&1; then
                sudo systemctl enable "$unit" >/dev/null 2>&1 || log_warn "Could not enable $unit"
            else
                log_warn "Unit not present yet (skipping enable): $unit"
            fi
        done
        log_ok "Applied sysctl settings and enabled system services/timers"
    fi
}

# ------------------------------------------------------------------------------
# Main Dispatch
# ------------------------------------------------------------------------------
log_info "Noir Obsidian & Blood Crimson restore starting (mode=$MODE, profile=${PROFILE:-default}, skip_packages=$SKIP_PACKAGES, dry_run=$DRY_RUN)"

case "$MODE" in
    all)
        if [ "$SKIP_PACKAGES" -eq 0 ]; then
            install_packages
        else
            log_info "Skipping package installation (--skip-packages)"
        fi
        install_user_configs
        install_system_configs
        ;;
    user-only)
        install_user_configs
        ;;
    system-only)
        install_system_configs
        ;;
esac

# Clean up empty backup directories if nothing needed backing up
if [ "$DRY_RUN" -eq 0 ]; then
    [ "$USER_BACKUP_CREATED" -eq 0 ] && [ -d "$USER_BACKUP_DIR" ] && rmdir "$USER_BACKUP_DIR" 2>/dev/null || true
fi

log_step "Restore Complete"
echo "Summary: $DEPLOYED_COUNT installed/updated, $UNCHANGED_COUNT already up-to-date."
[ "$USER_BACKUP_CREATED" -eq 1 ] && echo "User config backups: $USER_BACKUP_DIR"
[ "$SYS_BACKUP_CREATED" -eq 1 ] && echo "System config backups: $SYS_BACKUP_DIR"

if [ "${#WARNINGS[@]}" -gt 0 ]; then
    echo ""
    echo "Notes / Warnings (${#WARNINGS[@]}):"
    for w in "${WARNINGS[@]}"; do
        echo "  - $w"
    done
fi

echo ""
echo "Post-install checklist:"
echo "  1. Set Zsh as default shell (if not already): chsh -s /usr/bin/zsh"
echo "  2. If using the Acer Aspire A315-56 Kingston SATA SSD workaround, review the"
echo "     3-second suspend-to-ram mkinitcpio hook instructions in README.md."
echo "  3. Reboot so SDDM, zram, TLP, and Hyprland session env take full effect."
