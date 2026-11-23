# System-Level Configuration Targets & Optimizations

All files under `system/` mirror their target filesystem paths under `/` and should be installed with `0644` permissions owned by `root:root` (automatically handled by `./install.sh --all` or `./install.sh --system-only`).

## Target Path Mapping

| Repository Source | Live Target Path | Mode | Owner | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| `system/etc/sddm.conf.d/kde_settings.conf` | `/etc/sddm.conf.d/kde_settings.conf` | `0644` | `root:root` | Sets SDDM theme (`sddm-astronaut-theme`), cursor, and `JetBrainsMono Nerd Font` |
| `system/etc/sddm.conf.d/virtualkbd.conf` | `/etc/sddm.conf.d/virtualkbd.conf` | `0644` | `root:root` | Enables `qtvirtualkeyboard` input method in SDDM |
| `system/usr/share/sddm/themes/sddm-astronaut-theme/metadata.desktop` | `/usr/share/sddm/themes/sddm-astronaut-theme/metadata.desktop` | `0644` | `root:root` | Points `sddm-astronaut-theme` `ConfigFile` to `Themes/noir_crimson.conf` |
| `system/usr/share/sddm/themes/sddm-astronaut-theme/Themes/noir_crimson.conf` | `/usr/share/sddm/themes/sddm-astronaut-theme/Themes/noir_crimson.conf` | `0644` | `root:root` | Noir Obsidian & Blood Crimson theme config for SDDM Astronaut |
| `wallpapers/Bloody sky and a girl.jpeg` *(installed by `install.sh`)* | `/usr/share/sddm/themes/sddm-astronaut-theme/Backgrounds/noir_crimson.jpg` | `0644` | `root:root` | SDDM greeter background (deduplicated from `wallpapers/`) |
| `system/etc/tlp.d/99-laith-power.conf` | `/etc/tlp.d/99-laith-power.conf` | `0644` | `root:root` | Balanced AC/BAT power, HWP, SATA/AHCI DIPM, USB/Wi-Fi/audio PM for Acer Aspire A315-56 (`i3-1005G1`) |
| `system/etc/systemd/zram-generator.conf` | `/etc/systemd/zram-generator.conf` | `0644` | `root:root` | Compressed `zram0` swap (`ram / 2`, `zstd`, priority `100`) |
| `system/etc/sysctl.d/99-zram-tuning.conf` | `/etc/sysctl.d/99-zram-tuning.conf` | `0644` | `root:root` | ZRAM VM tuning (`vm.swappiness=150`, `page-cluster=0`, `watermark_boost_factor=0`, `watermark_scale_factor=125`) |
| `system/etc/systemd/journald.conf.d/00-size-limit.conf` | `/etc/systemd/journald.conf.d/00-size-limit.conf` | `0644` | `root:root` | Caps systemd journal disk usage at `100M` and `14day` |
| `system/etc/systemd/coredump.conf.d/00-size-limit.conf` | `/etc/systemd/coredump.conf.d/00-size-limit.conf` | `0644` | `root:root` | Caps systemd coredump storage at `100M` |
| `system/etc/conf.d/pacman-contrib` | `/etc/conf.d/pacman-contrib` | `0644` | `root:root` | Sets `PACCACHE_ARGS="-k1"` to retain only 1 cached version per installed package |
| `system/etc/systemd/system/paccache.service.d/prune-uninstalled.conf` | `/etc/systemd/system/paccache.service.d/prune-uninstalled.conf` | `0644` | `root:root` | Drop-in running `paccache -ruk0` after `paccache.service` to purge uninstalled packages |

## Enabled Systemd Units & Timers

- `sddm.service` — Display manager
- `tlp.service` — Power management (`power-profiles-daemon.service` masked if present to avoid conflicts)
- `systemd-oomd.service` — Userspace out-of-memory daemon
- `fstrim.timer` — Weekly SSD TRIM
- `paccache.timer` — Weekly pacman package cache pruning
- `bluetooth.service` — Bluetooth stack

## Intentionally Excluded from `install.sh`

- `/etc/fstab` (UUID-specific to disk partitions; `noatime` recommended manually in `README.md`)
- `/etc/mkinitcpio.conf` & `/etc/initcpio/{hooks,install}/suspend-to-ram` (boot-critical; documented in `README.md` under *Post-Install Hardware Note*)
