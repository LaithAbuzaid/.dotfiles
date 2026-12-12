# my hyprland setup

we got 6 themes mentioned below by AI slop

---

## Curated Multi-Theme Switcher (`Super + Shift + T`)

All desktop chrome—Hyprland borders, Waybar, unified GTK4 Layer-Shell popovers (`hypr-panel` for both media & PulseAudio/PipeWire audio), Rofi, Kitty, Mako, SwayOSD, Hyprlock, GTK2/3/4, Qt5/Qt6/KDE/Dolphin, pre-cached Papirus folder icons, Starship, Fastfetch, `btop`, `rmpc`, VSCodium, Firefox, and Obsidian—is driven from a single declarative JSON source of truth under `~/.config/hypr/themes/palettes/` and atomically rendered into `~/.config/hypr/themes/current/`.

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

## Fresh Manjaro / Arch Linux Restore Guide

### 1. Clone & Run the Installer

On a fresh Manjaro or vanilla **Arch Linux** installation (with `git`, `base-devel`, and `NetworkManager` active; on vanilla Arch, enable `multilib` if needed and ensure `pipewire`/`wireplumber` audio services are enabled):

```bash
sudo pacman -S --needed git
git clone git@github.com:LaithAbuzaid/.dotfiles.git ~/dotfiles
# or over HTTPS:
# git clone https://github.com/LaithAbuzaid/.dotfiles.git ~/dotfiles

cd ~/dotfiles
./install.sh --all
```

### Installer Flags

| Flag | Description |
| :--- | :--- |
| `--all` *(default)* | Installs repo + AUR packages, user configs/themes/icons/extensions, system configs, SDDM theme, and enables services/timers |
| `--user-only` | Deploys only user configs, wallpapers, icons/cursors, `gsettings`, Flatpak overrides, and app themes (no `sudo`, no package installs) |
| `--system-only` | Deploys only `system/` files (`/etc`, SDDM Astronaut Noir Crimson theme) and enables systemd services/timers |
| `--mpd-rmpc` | Runs the standalone `rmpc` + `mpd` restore (`scripts/restore-mpd-rmpc.sh`), forwarding extra flags like `--music-dir` and `--theme` |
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

Includes NVIDIA Wayland environment variables (`LIBVA_DRIVER_NAME=nvidia`, `NVD_BACKEND=direct`, `xwayland.force_zero_scaling`), VRR / `direct_scanout` / tearing tuning, flat mouse acceleration, desktop `hypridle` (no screen-dim or auto-suspend), `Super + Shift + G` unified `hypr-daemon` Game Mode toggle (with instant in-memory NVML GPU telemetry pause), workspaces `1–10` split across `DP-1` (`1–7`) and `HDMI-A-1` (`8–10`), single `nvibrant.service` autostart, multi-monitor active-display popovers + headphone sink sorting, dual-bar Waybar (`main-bar` on `DP-1` + `34px` gaming telemetry `secondary-bar` on `HDMI-A-1` with native `network`/`bluetooth` and event-driven GPU/Game-Mode pills), `1080p` Rofi/Kitty sizing, Discord global shortcuts (`F7`/`F8`/`F12`) + AULA F75 rotary knob (`F14`–`F16`), and CachyOS Zsh / desktop MPD paths.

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
7. **MPD Music Directory:** Desktop profile (`hosts/desktop/config/mpd/mpd.conf`) targets `~/Games_HDD1/MainMusicFolder/Music`, while laptop default (`config/mpd/mpd.conf`) targets `/mnt/data/Music`. For another layout or standalone setup, pass `--music-dir <path>` to `scripts/restore-mpd-rmpc.sh` or edit `~/.config/mpd/mpd.conf`.

---

## `rmpc` & `mpd` Music Setup

Self-contained, daemon-free local music player setup pairing **MPD** (`127.0.0.1:6600`) with **`rmpc` (`0.11.0+`)**, designed to work either integrated with this Hyprland desktop or restored standalone on any Linux distribution.

### Key Features

- **Compact, Decluttered TUI & Dynamic Themes:**
  - Focused 4-tab layout (`1` `Queue`, `2` `Playlists`, `3` `Lyrics`, `4` `Directories`) with unused views removed, compact 5-row header, and Nerd Font playback mode icons (`󰑖` Repeat, `󰒟` Random, `󰮯` Pac-Man Consume, `󰑘` Single) including distinct `oneshot` highlighting.
  - All 6 Hyprland palettes live under `config/rmpc/themes/` (`noir-obsidian-crimson`, `catppuccin-mocha`, `abyssal-void`, `ashen-monochrome`, `nature-green`, `cyberpunk`) plus `dark-red.ron` and `hypr-active.ron`. Switching Hyprland themes (`theme-engine.py`) renders `rmpc-theme.ron.tmpl` and hot-reloads any running `rmpc` instance live via `rmpc remote set theme`.
- **On-Demand Folder Playlists (`R` inside `rmpc`, Zero Background Watchers):**
  - Pressing `R` (or `r`) inside `rmpc` triggers `~/.config/rmpc/scripts/sync-playlists.sh` (**"Check for change in playlists"**), scanning `Calm`, `Headrape`, and `JapaneseSongs` under `music_directory` plus a combined `MixOfAll` `.m3u` playlist.
  - Skips hidden files, rewrites only playlists whose track list changed, triggers `mpc update --wait` when changes occur, and prints a status bar summary inside `rmpc`.
  - Pressing `a` in `Playlists` or `Directories` triggers `~/.config/rmpc/scripts/rmpc-play-shuffled.sh` to clear the queue, load the selection in a fresh random order (never starting on original track #1), and start playing immediately (`A` appends without clearing).
- **Synchronized Lyrics & Automatic `.lrc` Fetching (`L` inside `rmpc`):**
  - Dedicated `Lyrics` tab (`3`) with live `.lrc` indexing and hot-reload (`~/.local/share/rmpc/lyrics/`).
  - Track changes invoke `~/.config/rmpc/scripts/fetch-lyrics.sh`, which extracts embedded synced lyrics offline via `ffprobe` or falls back to LRCLIB (`/api/get` then `/api/search`) with YouTube/Japanese filename cleanup and a 14-day negative miss cache (`~/.cache/rmpc/lyrics-miss-cache.json`). Press `L` anytime to force-refetch.
- **Hyprland Controls & MPD-First Waybar Widget:**
  - **Zero-GTK Hardware & Waybar Client (`hypr-panel-ctl`):** AULA F75 rotary knob (`code:193` / `code:192` / `code:194`) adjusts MPD volume silently in `±2%` steps and toggles playback via Unix socket (`hypr-panel-ctl mpd ...`); mouse DPI button (`XF86AudioNext`) skips tracks across workspaces and fullscreen games with zero OSD popups.
  - **Unified Popover Daemon (`hypr-panel`):** Resident native Rust + GTK 4 (`gtk4-layer-shell`) daemon (`tools/hypr-panel`) hosting both the Media Popover and PulseAudio/PipeWire Audio Popover, event-driven Waybar streaming (`hypr-panel-ctl waybar`), strict MPD-first priority (`MPD Playing` > `MPRIS Playing` > `MPD Paused` > `MPRIS Paused`), persistent MPD `idle` + native D-Bus MPRIS2 + native `libpulse` event monitoring, in-process cover-art decoding/cropping (`82×82` card-locked, zero `glycin`/`bwrap`), live 6-theme CSS hot-reload, and MPD-only playlist switcher (`Mix`, `Headrape`, `Calm`).

### Required Packages (`rmpc` + `mpd`)

| Component | Arch / CachyOS | Debian / Ubuntu / Fedora / Generic | Role |
| :--- | :--- | :--- | :--- |
| MPD + Client | `mpd` `mpc` | `mpd` `mpc` | Music daemon + lightweight CLI (`mpc update`, silent media controls) |
| Terminal Client | `rmpc` | `rmpc` | TUI player, album art, synced lyrics UI, IPC remote |
| Script Runtime | `python` | `python3` | Runs `sync-playlists.sh`, `fetch-lyrics.sh`, and `rmpc-play-shuffled.sh` |
| Audio Probe & Net | `ffmpeg` `curl` `jq` | `ffmpeg` (`ffprobe`) `curl` `jq` | Embedded `.lrc` extraction + optional CLI utilities |
| Icons *(optional)* | `ttf-jetbrains-mono-nerd` | Any Nerd Font | Renders `󰑖` `󰒟` `󰮯` `󰑘` mode icons cleanly |

```bash
# Arch / CachyOS (standalone packages)
sudo pacman -S --needed mpd mpc rmpc python ffmpeg curl jq
```

### Restore Commands

**1. Full Dotfiles Restore (post-format recovery):**

```bash
git clone https://github.com/LaithAbuzaid/.dotfiles.git ~/dotfiles
cd ~/dotfiles

# Desktop PC (Hyprland + Waybar + rmpc/mpd + AULA F75 / mouse binds):
./install.sh --all --profile desktop

# Configs only without reinstalling packages:
./install.sh --user-only --profile desktop
```

**2. Standalone `rmpc` + `mpd`-Only Restore (any Linux machine, zero Hyprland/Waybar):**

```bash
git clone https://github.com/LaithAbuzaid/.dotfiles.git ~/dotfiles
cd ~/dotfiles

# Main PC (auto-detects ~/Games_HDD1/MainMusicFolder/Music):
./scripts/restore-mpd-rmpc.sh
# or via install.sh:
./install.sh --mpd-rmpc

# Any other Linux machine with custom music folder & theme:
./scripts/restore-mpd-rmpc.sh --music-dir ~/Music --theme catppuccin-mocha
```

- Automatically backs up existing `~/.config/mpd` and `~/.config/rmpc` files to `~/.dotfiles-mpd-rmpc-backup-<timestamp>/`.
- Never mutates tracked repository files; renders `~/.config/mpd/mpd.conf`, `~/.config/rmpc/config.ron`, scripts, and the chosen `hypr-active.ron` fallback cleanly for the target `$HOME` and `--music-dir`.
- Enables/restarts `systemctl --user mpd.service` when `systemd --user` is active (or pass `--no-systemd`), and syncs `Calm`/`Headrape`/`JapaneseSongs`/`MixOfAll` playlists automatically if those folders exist (or pass `--no-sync`).

---

## Hyprland Keybinds Reference

| Category | Keybind | Action |
| :--- | :--- | :--- |
| **Apps & Overlays** | `Super + Return` | Open Kitty terminal |
| | `Super + Space` | Rofi app launcher |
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
| | `Super + D` | Show Desktop toggle (lowest empty workspace `1–5` on focused monitor) |
| | `Super + Grave` (`` ` ``) / `Super + Shift + Grave` | Toggle / move window to scratchpad |
| **Screenshots** | `Print` / `Super + Shift + S` | Region capture → clipboard & `~/Pictures/Screenshots` |
| | `Shift + Print` | Full-screen capture → clipboard & `~/Pictures/Screenshots` |
| | `Super + Ctrl + S` | Region capture → annotate with `swappy` |
| **Hardware & Input** | `XF86AudioRaise/Lower/Mute/MicMute` | Volume / mute via `swayosd-client` (works locked) |
| | `XF86MonBrightnessUp/Down` | Backlight via `swayosd-client` (works locked) |
| | `XF86AudioPlay/Pause/Next/Prev` | Media control via `playerctl` (works locked) |
| | `Alt + Shift` | Toggle US / Arabic (`us,ara`) keyboard layout |

---

## Unified Headless Hyprland Daemon (`hypr-daemon`)

`hypr-daemon` (`tools/hypr-daemon`) consolidates automatic/manual Game Mode, zero-fork NVIDIA GPU telemetry, the `empty` workspace submap controller, and `Super + D` show-desktop into one lightweight Rust binary with **zero idle CPU** and **zero idle Waybar forks**.

- **Game Mode (Auto + Manual):** Blocks on Hyprland's `.socket2.sock` via `poll(2)`, tracks game windows (`j/clients` + `openwindow`/`closewindow`), handles `Super + Shift + G` / Waybar pill toggles (`hypr-daemon gamemode toggle`), batches `eval hl.config(...)` overrides on `0 -> 1`, writes `$XDG_RUNTIME_DIR/hypr-gamemode.state`, and restores cleanly on `1 -> 0` or `SIGTERM`/`SIGINT`.
- **Zero-Fork NVML GPU Telemetry (`hypr-daemon waybar-gpu`):** Dynamically loads `libnvidia-ml.so.1` once and pauses telemetry immediately on an internal `Condvar` while Game Mode is active (0 ms delay, zero `nvidia-smi` interrupts mid-game).
- **Empty-Workspace Submap & Show Desktop:** Synchronizes the `empty` type-to-search Rofi submap on `.socket2.sock` events via batched IPC (`0` polling) and implements `hypr-daemon show-desktop`.
- **Deployed config:** `~/.config/hypr-gamemode/config.toml`
- **User service:** `~/.config/systemd/user/hypr-daemon.service` (`PartOf=graphical-session.target`)

### Build & Install (`rust` / `cargo` required)

```bash
cd ~/dotfiles/tools/hypr-daemon
cargo build --release
install -Dm755 target/release/hypr-daemon ~/.local/bin/hypr-daemon
systemctl --user daemon-reload
systemctl --user enable --now hypr-daemon.service
```

---

## Unified Waybar Media & Audio Popover Daemon (`hypr-panel` + `hypr-panel-ctl`)

`hypr-panel` (`tools/hypr-panel`) splits into two binaries from one Cargo workspace: a resident GTK 4 + `gtk4-layer-shell` daemon (`hypr-panel daemon`, `GSK_RENDERER=cairo`, `GDK_DISABLE=vulkan,gl`) and a pure-`std` zero-GTK client (`hypr-panel-ctl`) linked solely to `libc` / `libgcc_s`.

- **Zero-Fork Event-Driven Backends:** Persistent TCP `idle` to MPD (`127.0.0.1:6600`), native `gio::DBusConnection` MPRIS2 subscription, and native `libpulse-binding` `ThreadedMainloop` callbacks for output/mic volume, mute, sink/port switching, and per-app routing—eliminating `wpctl`/`pactl`/`playerctl` subprocesses.
- **In-Process Locked Cover Art:** Decodes MPD (`readpicture`/`albumart` + folder fallback) and file/remote cover bytes in-process via the `image` crate, center-crops 1:1, resizes to `82×82` `gdk::MemoryTexture` with locked GTK measurement (zero card stretching, zero `glycin`/`bwrap`).
- **Live 6-Theme Hot-Reload:** Watches `~/.config/hypr/themes/current/` via dual `gio::FileMonitor`s and receives instant `hypr-panel-ctl reload-theme` pings from `theme-engine.py`.

### Build & Install (`rust` / `cargo`, `gtk4`, `gtk4-layer-shell`, `libpulse` required)

```bash
sudo pacman -S --needed rust gtk4 gtk4-layer-shell libpulse
cd ~/dotfiles/tools/hypr-panel
cargo build --release
install -Dm755 target/release/hypr-panel ~/.local/bin/hypr-panel
install -Dm755 target/release/hypr-panel-ctl ~/.local/bin/hypr-panel-ctl
systemctl --user daemon-reload
systemctl --user enable --now hypr-panel.service
```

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
