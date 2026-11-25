# Noir Obsidian & Curated Multi-Theme Hyprland Dotfiles

Complete, self-contained, reproducible dotfiles and system configuration for **Manjaro / Arch Linux** + **Hyprland (`0.56.2+` Lua config)**, featuring an atomic, zero-daemon **Curated Multi-Theme Switcher** (defaulting to **Noir Obsidian & Blood Crimson**) tuned for an Intel `i3-1005G1` / 8 GB RAM / `1366×768` laptop.

---

## Curated Multi-Theme Switcher (`Super + Shift + T`)

All desktop chrome—Hyprland borders, Waybar, GTK3 Layer-Shell popovers (audio + media), Rofi, Kitty, Mako, SwayOSD, Hyprlock, GTK2/3/4, Qt5/Qt6/KDE/Dolphin, pre-cached Papirus folder icons, Starship, Fastfetch, `btop`, `rmpc`, VSCodium, Firefox, and Obsidian—is driven from a single declarative JSON source of truth under `~/.config/hypr/themes/palettes/` and atomically rendered into `~/.config/hypr/themes/current/`.

| Theme ID | Display Name | Base / Surface / Elevated | Primary / Secondary / Bright | `on_accent` | Papirus Folders |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `noir-obsidian-crimson` *(default)* | Noir Obsidian & Crimson | `#090708` / `#110C0E` / `#1A1215` | `#C81018` / `#3D0A0E` / `#F24455` | `#EAE0E0` | `Papirus-Dark-Crimson` (`carmine`) |
| `catppuccin-mocha` | Catppuccin Mocha | `#11111B` / `#181825` / `#1E1E2E` | `#CBA6F7` / `#89B4FA` / `#F5C2E7` | `#11111B` | `Papirus-Dark-Violet` (`violet`) |
| `abyssal-void` | Abyssal Void & Violet | `#08070D` / `#100E1A` / `#19152B` | `#9333EA` / `#3B0764` / `#C084FC` | `#FAF5FF` | `Papirus-Dark-Violet` (`violet`) |
| `ashen-monochrome` | Ashen Monochrome | `#09090B` / `#141417` / `#1E1E22` | `#E4E4E7` / `#52525B` / `#FAFAFA` | `#09090B` | `Papirus-Dark-Grey` (`grey`) |
| `nature-green` | Nature Green | `#060A08` / `#0C1410` / `#13221B` | `#10B981` / `#064E3B` / `#34D399` | `#04150E` | `Papirus-Dark-Teal` (`teal`) |
| `cyberpunk` | Cyberpunk Neon | `#070913` / `#0D1124` / `#161C3A` | `#00F0FF` / `#FF2A85` / `#67F8FF` | `#070913` | `Papirus-Dark-Cyan` (`cyan`) |

### Theme & Wallpaper CLI Usage

- **Interactive Rofi Theme Picker:** `Super + Shift + T` (`theme-picker-rofi.sh`)
- **Theme-Scoped Wallpaper Picker:** `Super + W` (`wallpaper-picker.sh`) — opens scoped to `~/Desktop/Wallpaper/<active-theme>/` with cached thumbnails in `~/.cache/hypr-wall-thumbs/` and a pinned **`[ All Wallpapers ]`** entry to browse all 6 folders.

```bash
# Switch theme + apply its saved (or default) wallpaper
~/.config/hypr/scripts/theme-switcher.sh cyberpunk

# Cycle themes / inspect state
~/.config/hypr/scripts/theme-switcher.sh --next
~/.config/hypr/scripts/theme-switcher.sh --prev
~/.config/hypr/scripts/theme-switcher.sh --current
~/.config/hypr/scripts/theme-switcher.sh --list

# Switch UI palette while keeping current wallpaper
~/.config/hypr/scripts/theme-switcher.sh catppuccin-mocha --no-wallpaper

# Validate all palettes, wallpapers, and template renders without modifying files
~/.config/hypr/scripts/theme-switcher.sh --dry-run cyberpunk

# Auto-synced Spicetify (`hypr-sync`) runs automatically on theme switch; trigger manual repair anytime:
~/.config/hypr/scripts/spicetify-sync.sh --repair

# Opt-in SDDM greeter accent & wallpaper sync (uses /var/lib/sddm-theme-sync with zero sudo when hypr-sync is installed)
~/.config/hypr/scripts/theme-switcher.sh nature-green --sync-sddm
```

---

## Repository Structure

```text
~/dotfiles/
├── install.sh              # Idempotent installer (--all, --user-only, --system-only, --profile <name>, --skip-packages, --dry-run)
├── README.md               # Restore instructions, keybinds, SDDM setup, hardware & boot hook notes
├── config/                 # Default laptop ~/.config targets (+ .gtkrc-2.0)
│   ├── hypr/               # hyprland.lua, lua/*.lua, themes/{palettes,templates,current}, scripts (theme-engine.py, popovers)
│   ├── waybar/             # Top bar (28px, 1366x768) + custom audio/media GTK Layer Shell popovers
│   ├── rofi/               # App launcher, theme picker, power menu, 3x3 wallpaper grid, cheatsheet
│   ├── mako/               # Notification daemon (+ DND mode)
│   ├── swayosd/            # Volume / mic / brightness OSD
│   ├── xdg-desktop-portal/ # Hyprland + GTK file chooser portal routing
│   ├── gtk-3.0/ gtk-4.0/ gtk-2.0/ xsettingsd/
│   ├── qt5ct/ qt6ct/ kdeglobals dolphinrc
│   ├── kitty/ zsh/ starship.toml fastfetch/ btop/ rmpc/ mpd/
│   ├── VSCodium/ codium-flags.conf
│   ├── firefox/            # Theme-only user.js + chrome/{hypr-colors,userChrome,userContent}.css (zero profile data)
│   ├── obsidian/           # hypr-theme.css snippet only (zero vault notes)
│   └── spicetify/          # hypr-sync (SSOT dynamic theme) + NoirCrimson + marketplace snippet
├── hosts/                  # Optional machine-specific profile overlays (--profile <name>)
│   └── desktop/            # CachyOS + NVIDIA RTX 4060 dual-monitor 1080p@144Hz desktop overrides (Wayland env, VRR, flat mouse, gamemode, dual-bar Waybar, 1080p Rofi/Kitty, Discord/AULA F75 binds)
├── sddm/                   # Portable Qt6 SDDM themes
│   └── hypr-sync/          # Pure Qt6/QML obsidian-glass SDDM theme (auto-synced with theme-switcher.sh & Super+W)
├── local/                  # ~/.local/share & ~/.icons templates (NoirCrimson.colors, HyprActiveTheme.colors, dolphinui.rc, .desktop)
├── wallpapers/             # 6 curated wallpaper folders mapped 1:1 to themes
├── system/                 # /etc & /usr/share SDDM, TLP, ZRAM, journald, coredump, paccache configs + TARGETS.md
├── packages/               # pkglist-repo.txt, pkglist-aur.txt, pkglist-rice-runtime.txt, vscodium-extensions.txt
└── scripts/                # install-sddm.sh, install-spicetify-hook.sh, generate-papirus-themes.sh, install-macos-cursor.sh, audit-secrets.sh
```

---

## Fresh Manjaro / Arch Linux Restore Guide

### 1. Clone & Run the Installer

On a fresh Manjaro or vanilla **Arch Linux** installation (with `git`, `base-devel`, and `NetworkManager` active; on vanilla Arch, enable `multilib` if needed and ensure `pipewire`/`wireplumber` audio services are enabled):

```bash
sudo pacman -S --needed git
git clone git@github.com:LaithAbuzaid/hyprland-noir-crimson-dotfiles.git ~/dotfiles
# or over HTTPS:
# git clone https://github.com/LaithAbuzaid/hyprland-noir-crimson-dotfiles.git ~/dotfiles

cd ~/dotfiles
./install.sh --all
```

### Installer Flags

| Flag | Description |
| :--- | :--- |
| `--all` *(default)* | Installs repo + AUR packages, user configs/themes/icons/extensions, system configs, SDDM theme, and enables services/timers |
| `--user-only` | Deploys only user configs, wallpapers, icons/cursors, `gsettings`, Flatpak overrides, and app themes (no `sudo`, no package installs) |
| `--system-only` | Deploys only `system/` files (`/etc`, SDDM Astronaut Noir Crimson theme) and enables systemd services/timers |
| `--profile <name>` | Overlays host-specific config files from `hosts/<name>/` cleanly on top of the default laptop configs (e.g. `--profile desktop`) |
| `--skip-packages` | Skips `pacman`, AUR helper, and VSCodium extension installs |
| `--dry-run` | Previews every action without touching any files or running privileged commands |

Existing files that differ from the repository are automatically backed up to `~/.dotfiles-backup-<timestamp>/` (and `/etc/dotfiles-backup-<timestamp>/` for system configs). Identical files are skipped idempotently.

#### Desktop PC Profile (`--profile desktop`)

The default repository files remain tuned for the laptop (`1366×768`, Intel iGPU, ELAN touchpad, TLP). For the desktop PC (**CachyOS + NVIDIA RTX 4060**, dual-monitor `DP-1 1920×1080@144Hz` + `HDMI-A-1 1366×768@60Hz`), apply the overlay from `hosts/desktop/`:

```bash
./install.sh --user-only --profile desktop
```

Or on a full restore (skips laptop-only `tlp.service` / `/etc/tlp.d/99-laith-power.conf`):

```bash
./install.sh --all --profile desktop
```

Includes NVIDIA Wayland environment variables (`LIBVA_DRIVER_NAME=nvidia`, `NVD_BACKEND=direct`, `xwayland.force_zero_scaling`), VRR / `direct_scanout` / tearing tuning, flat mouse acceleration, desktop `hypridle` (no screen-dim or auto-suspend), `Super + Shift + G` `gamemode.sh` toggle, workspaces `1–10` split across `DP-1` (`1–7`) and `HDMI-A-1` (`8–10`), `nvibrant` autostart, multi-monitor active-display popovers + headphone sink sorting, dual-bar Waybar (`main-bar` on `DP-1` + `34px` gaming telemetry `secondary-bar` on `HDMI-A-1` with GPU/CPU/RAM/mic/Game-Mode pills), `1080p` Rofi/Kitty sizing, Discord global shortcuts (`F7`/`F8`/`F12`) + AULA F75 rotary knob (`F14`–`F16`), and CachyOS Zsh / desktop MPD paths.

#### Dynamic Qt6 SDDM Login Screen (`hypr-sync`)

Both the desktop PC and laptop can install the lightweight pure-Qt6/QML SDDM theme (`sddm/hypr-sync/`) that automatically mirrors your last-selected theme palette and wallpaper with **zero `sudo`** on theme or wallpaper switches via `/var/lib/sddm-theme-sync/`:

```bash
# Install and activate hypr-sync (works on both CachyOS and Manjaro)
sudo ~/dotfiles/scripts/install-sddm.sh "$USER"

# Preview the greeter safely in windowed test mode
sddm-greeter-qt6 --test-mode --theme /usr/share/sddm/themes/hypr-sync

# Roll back cleanly if ever needed
sudo ~/dotfiles/scripts/install-sddm.sh --uninstall "$USER"
```

### 2. Post-Install Steps

1. **Default Shell:** Switch your login shell to Zsh:
   ```bash
   chsh -s /usr/bin/zsh
   ```
2. **Firefox Theme:** If Firefox had not been launched before running `./install.sh`, launch Firefox once to generate `*.default-release`, close it, and run `./install.sh --user-only`.
3. **Obsidian Snippet:** Open your vault, go to **Settings → Appearance → CSS snippets**, click reload, and enable `hypr-theme` (synced dynamically on theme switch).
4. **Spotify + Spicetify (`hypr-sync`):** `theme-engine.py` automatically generates `~/.config/spicetify/Themes/hypr-sync/color.ini` and spawns `~/.config/hypr/scripts/spicetify-sync.sh` on every theme switch (preserving your existing `extensions` and `custom_apps`, including Marketplace). If you previously enabled an in-app Marketplace theme, disable it once inside Spotify's Marketplace UI so `hypr-sync` controls colors cleanly. To harden against `spotify` / `spicetify-cli` updates overwriting `/opt/spotify` permissions or breaking patches, install the pacman PostTransaction hook once:
   ```bash
   sudo ~/dotfiles/scripts/install-spicetify-hook.sh "$USER"
   # Manual repair anytime:
   ~/.config/hypr/scripts/spicetify-sync.sh --repair
   ```
5. **Vanilla Arch Linux Notes:** `install.sh` skips `pacman` packages not in the active sync DB (`--skip-packages` also works cleanly). All runtime paths use `$HOME`/XDG conventions (`__HOME__` tokens in this repo are expanded by `install.sh`), and `scripts/generate-papirus-themes.sh` pre-caches all 5 deduplicated Papirus folder variants under `~/.local/share/icons/`.
6. **Antigravity Launcher:** `antigravity.desktop` points to `~/Desktop/Antigravity-x64/antigravity`. Place or symlink the extracted Antigravity binary there if used.
7. **MPD Music Directory:** `config/mpd/mpd.conf` sets `music_directory "/mnt/data/Music"`. Adjust this path if your music library lives elsewhere on a new machine.

---

## Hyprland Keybinds Reference

| Category | Keybind | Action |
| :--- | :--- | :--- |
| **Apps & Overlays** | `Super + Return` | Open Kitty terminal |
| | `Super + Space` / `Super + D` | Rofi app launcher |
| | `Super + B` | Launch Firefox |
| | `Super + E` | Launch Dolphin (`XDG_MENU_PREFIX=plasma-`) |
| | `Super + /` / `Super + F1` | Searchable Hyprland keybinds cheatsheet |
| | `Super + W` | Theme-scoped 3×3 wallpaper grid picker (`[ All Wallpapers ]` toggle) |
| | `Super + Shift + T` | Curated Multi-Theme Switcher (Rofi palette picker) |
| | `Super + V` | Clipboard history (`cliphist` + Rofi) |
| | `Super + X` | Power menu (Lock / Suspend / Logout / Reboot / Shutdown) |
| | `Super + Esc` / `Super + Alt + L` | Lock screen (`hyprlock`) |
| | `Super + Shift + N` | Toggle Do Not Disturb (`makoctl`) |
| | `Super + Shift + C` | Color picker (`hyprpicker -a`) |
| **Empty Workspace** | `a–z` / `A–Z` / `0–9` *(on empty workspace)* | Opens Rofi launcher pre-filtered with typed character (`Esc` resets) |
| **Windows** | `Super + Q` | Close active window |
| | `Super + F` | Toggle fullscreen |
| | `Super + Shift + F` | Toggle maximized (borderless/gapless, keeps Waybar) |
| | `Super + T` | Toggle floating |
| | `Super + S` | Toggle dwindle split |
| **Focus / Move / Resize** | `Super + H/J/K/L` or `Arrows` | Move focus |
| | `Super + Shift + H/J/K/L` or `Arrows` | Move window |
| | `Super + Ctrl + H/J/K/L` or `Arrows` | Resize window (`±40px`, repeatable) |
| | `Super + Left Drag` / `Right Drag` | Drag / resize window with mouse |
| **Workspaces** | `Super + 1..9` | Switch to workspace `1..9` |
| | `Super + Shift + 1..9` | Move window to workspace `1..9` |
| | `Super + Tab` / `Super + Shift + Tab` | Next / previous workspace |
| | `Super + Scroll` / 3-finger swipe | Cycle workspaces |
| | `Super + Grave` (`` ` ``) / `Super + Shift + Grave` | Toggle / move window to scratchpad |
| **Screenshots** | `Print` / `Super + Shift + S` | Region capture → clipboard & `~/Pictures/Screenshots` |
| | `Shift + Print` | Full-screen capture → clipboard & `~/Pictures/Screenshots` |
| | `Super + Ctrl + S` | Region capture → annotate with `swappy` |
| **Hardware & Input** | `XF86AudioRaise/Lower/Mute/MicMute` | Volume / mute via `swayosd-client` (works locked) |
| | `XF86MonBrightnessUp/Down` | Backlight via `swayosd-client` (works locked) |
| | `XF86AudioPlay/Pause/Next/Prev` | Media control via `playerctl` (works locked) |
| | `Alt + Shift` | Toggle US / Arabic (`us,ara`) keyboard layout |

---

## Architecture & System Optimizations

- **Hyprland Lua Modular Config:** `hyprland.lua` loads focused submodules (`monitors.lua`, `env.lua`, `input.lua`, `appearance.lua`, `rules.lua`, `autostart.lua`, `keybinds.lua`). Hyprland environment variables stay isolated from KDE Plasma sessions.
- **Battery-First Compositor:** Blur and shadows disabled; crisp, short cubic-bezier animations; `hypridle` dims at 3m, locks at 5m, DPMS off at 6m, and suspends at 15m.
- **Unified Toolkits & Icons:** `adw-gtk3-dark` + dynamic GTK3/GTK4 `@define-color` overrides, Flatpak read-only overrides, `qt5ct`/`qt6ct` Breeze palettes + KDE `HyprActiveTheme.colors`, `macOS` cursor (`v2.0.1`), and 5 pre-cached Papirus folder variants (`Papirus-Dark-{Crimson,Violet,Grey,Teal,Cyan}`) generated once by `scripts/generate-papirus-themes.sh` for sub-5ms icon switching.
- **Zero-Daemon Switching:** No background watcher or polling service; `theme-engine.py` runs strictly on demand under `flock`, validates and stages all 19 templates atomically via `os.replace()`, enforces a 210 MiB RSS hygiene ceiling on `hyprpaper`, and exits in `< 400ms`.
- **Power & Thermal (`system/etc/tlp.d/99-laith-power.conf`):** Tuned for Acer Aspire A315-56 (`i3-1005G1` Ice Lake): `powersave` governor + HWP dynamic boost, `balance_performance`/`balance_power` EPP, SATA/AHCI `med_power_with_dipm`, PCIe runtime PM, USB autosuspend, and audio power saving.
- **Memory & Storage Hygiene:** 50% RAM ZRAM (`zstd`) with high swappiness (`150`) and zero page-cluster (`99-zram-tuning.conf`), `systemd-oomd`, `100M` caps on both `journald` and `systemd-coredump`, `paccache -k1` + uninstalled pruning drop-in, and weekly `fstrim.timer`.
- **Mount Options (`/etc/fstab`):** Ensure `noatime` is set on root and data partitions (`ext4`) to reduce SSD metadata writes.

---

## Post-Install Hardware Note: 3-Second `suspend-to-ram` Boot Hook

> [!IMPORTANT]
> `install.sh` **intentionally does not touch `/boot`, `/etc/mkinitcpio.conf`, or `/etc/initcpio/`**. Apply this manually only if you are restoring onto hardware with the same BIOS/controller quirk (e.g., Acer Aspire A315-56 with Kingston SATA SSD where the SSD is undetected on cold boot until an S3 suspend/resume cycle + `hdparm --security-freeze`).

1. Create `/etc/initcpio/hooks/suspend-to-ram`:

```sh
#!/usr/bin/ash

run_hook() {
    FILE='/sys/class/rtc/rtc0/wakealarm'
    EPOCH_TIME="$(date '+%s')"

    if ! echo 0 > "$FILE"; then
        reboot -f
    elif ! echo "$((EPOCH_TIME + 3))" > "$FILE"; then
        reboot -f
    elif ! echo mem > /sys/power/state; then
        reboot -f
    fi

    sleep 1s

    for disk in /dev/disk/by-id/ata-*; do
        [ -e "$disk" ] && hdparm --security-freeze "$disk" >/dev/null 2>&1
    done
}
```

2. Create `/etc/initcpio/install/suspend-to-ram`:

```bash
#!/bin/bash

build() {
    add_binary date
    add_binary hdparm
    add_runscript
}

help() {
    echo "Suspend to RAM before filesystems get mounted so the initial ramdisk can see the internal storage"
}
```

3. Mark both scripts executable and insert `suspend-to-ram` between `filesystems` and `fsck` in `/etc/mkinitcpio.conf`:

```bash
sudo chmod +x /etc/initcpio/hooks/suspend-to-ram /etc/initcpio/install/suspend-to-ram
# Edit /etc/mkinitcpio.conf so HOOKS contains:
# HOOKS=(base udev autodetect microcode kms modconf block keyboard keymap consolefont plymouth filesystems suspend-to-ram fsck)
sudo mkinitcpio -P
```
