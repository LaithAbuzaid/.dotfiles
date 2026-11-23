# Noir Obsidian & Blood Crimson — Hyprland Dotfiles

Complete, self-contained, reproducible dotfiles and system configuration for **Manjaro Linux** + **Hyprland (`0.56.2+` Lua config)**, tuned for lightweight battery efficiency and a unified **Noir Obsidian & Blood Crimson** aesthetic across every layer of the desktop.

---

## Color Palette

| Token | Hex | Role |
| :--- | :--- | :--- |
| `void` | `#090708` | Deepest obsidian canvas & terminal background |
| `surface0` | `#110C0E` | Primary window, bar, sidebar, and OSD surface |
| `surface1` | `#1A1215` | Elevated cards, inputs, Waybar pills |
| `surface2` | `#24181C` | Hover & secondary selection background |
| `surface3` | `#2F2025` | Subtle structural borders |
| `oxblood` | `#3D0A0E` | Inactive borders & subtle dividers |
| `burgundy` | `#6B0F16` | Focused container borders & gradients |
| `velvet` | `#9E1420` | Destructive surface accent |
| `crimson` | `#C81018` | Primary blood-crimson accent & active workspace |
| `crimson_hi` | `#D91E2A` | Button hover & primary accent highlight |
| `spark` | `#F24455` | Cursors, alerts, URIs & active indicators |
| `fg_primary` | `#EAE0E0` | Primary warm alabaster text |
| `fg_secondary` | `#A69295` | Secondary muted rose-grey text |
| `fg_muted` | `#6E5B5E` | Inactive / comment text |

---

## Repository Structure

```text
~/dotfiles/
├── install.sh              # Idempotent installer (--all, --user-only, --system-only, --skip-packages, --dry-run)
├── README.md               # Restore instructions, keybinds, hardware & boot hook notes
├── config/                 # User ~/.config targets (+ .gtkrc-2.0)
│   ├── hypr/               # hyprland.lua, lua/*.lua modules, hyprpaper/lock/idle, Waybar/Rofi scripts
│   ├── waybar/             # Top bar (28px, 1366x768) + custom audio/media GTK Layer Shell popovers
│   ├── rofi/               # App launcher, power menu, 3x3 wallpaper grid, keybinds cheatsheet
│   ├── mako/               # Notification daemon (+ DND mode)
│   ├── swayosd/            # Volume / mic / brightness OSD
│   ├── xdg-desktop-portal/ # Hyprland + GTK file chooser portal routing
│   ├── gtk-3.0/ gtk-4.0/ gtk-2.0/ xsettingsd/
│   ├── qt5ct/ qt6ct/ kdeglobals dolphinrc
│   ├── kitty/ zsh/ starship.toml fastfetch/ btop/ rmpc/ mpd/
│   ├── VSCodium/ codium-flags.conf
│   ├── firefox/            # Theme-only user.js + chrome/{userChrome,userContent}.css (zero profile data)
│   ├── obsidian/           # noir-crimson.css snippet only (zero vault notes)
│   └── spicetify/          # NoirCrimson Spotify theme
├── local/                  # ~/.local/share & ~/.icons templates (NoirCrimson.colors, dolphinui.rc, .desktop, index.theme)
├── wallpapers/             # Desktop & lockscreen/SDDM wallpaper collection
├── system/                 # /etc & /usr/share SDDM, TLP, ZRAM, journald, coredump, paccache configs + TARGETS.md
├── packages/               # pkglist-repo.txt, pkglist-aur.txt, pkglist-rice-runtime.txt, vscodium-extensions.txt
└── scripts/                # Papirus-Dark-Crimson generator, macOS cursor installer, secret/path auditor
```

---

## Fresh Manjaro Restore Guide

### 1. Clone & Run the Installer

On a fresh Manjaro installation (with internet access and an active user account):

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
| `--skip-packages` | Skips `pacman`, AUR helper, and VSCodium extension installs |
| `--dry-run` | Previews every action without touching any files or running privileged commands |

Existing files that differ from the repository are automatically backed up to `~/.dotfiles-backup-<timestamp>/` (and `/etc/dotfiles-backup-<timestamp>/` for system configs). Identical files are skipped idempotently.

### 2. Post-Install Steps

1. **Default Shell:** Switch your login shell to Zsh:
   ```bash
   chsh -s /usr/bin/zsh
   ```
2. **Firefox Theme:** If Firefox had not been launched before running `./install.sh`, launch Firefox once to generate `*.default-release`, close it, and run `./install.sh --user-only`.
3. **Obsidian Snippet:** Open your vault, go to **Settings → Appearance → CSS snippets**, click reload, and enable `noir-crimson`.
4. **Spotify + Spicetify:** Launch Spotify and log in once, then run:
   ```bash
   spicetify config current_theme NoirCrimson color_scheme NoirCrimson
   spicetify backup apply
   ```
5. **VSCodium Noir Crimson Workbench Colors (Optional):** Live VSCodium uses `Catppuccin Mocha` by default (`config/VSCodium/User/settings.json`). If you also want the custom `#090708`/`#C81018` workbench overrides extracted from Code-OSS, merge `config/VSCodium/noir-crimson-workbench-colors.json` into `~/.config/VSCodium/User/settings.json`.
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
| | `Super + W` | Visual 3×3 wallpaper grid picker |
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
- **Unified Toolkits & Icons:** `adw-gtk3-dark` + custom GTK3/GTK4 `@define-color` overrides, Flatpak read-only overrides, `qt5ct`/`qt6ct` Breeze palettes + KDE `NoirCrimson.colors`, `macOS` cursor (`v2.0.1`), and `Papirus-Dark-Crimson` (1,392 carmine folder symlinks dynamically generated by `scripts/generate-papirus-crimson.sh`).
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
