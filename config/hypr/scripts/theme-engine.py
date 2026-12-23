#!/usr/bin/env python3
"""Atomic, zero-overhead curated multi-theme switcher for Hyprland."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

THEME_ORDER = [
    "noir-obsidian-crimson",
    "catppuccin-mocha",
    "abyssal-void",
    "ashen-monochrome",
    "nature-green",
    "cyberpunk",
]

REQUIRED_METADATA_KEYS = (
    "id",
    "display_name",
    "tagline",
    "wallpaper_dir",
    "default_wallpaper",
    "papirus_folder_color",
    "papirus_icon_theme",
    "vscodium_base_theme",
)

REQUIRED_COLOR_KEYS = (
    "bg_base",
    "bg_surface",
    "bg_elevated",
    "bg_overlay",
    "bg_selection",
    "border_active_start",
    "border_active_end",
    "border_inactive",
    "border_subtle",
    "shadow_color",
    "accent_primary",
    "accent_secondary",
    "accent_bright",
    "accent_muted",
    "accent_hover",
    "on_accent",
    "text_primary",
    "text_secondary",
    "text_muted",
    "status_ok",
    "status_warn",
    "status_err",
    "status_info",
    "cursor",
    "cursor_text",
    "color0",
    "color1",
    "color2",
    "color3",
    "color4",
    "color5",
    "color6",
    "color7",
    "color8",
    "color9",
    "color10",
    "color11",
    "color12",
    "color13",
    "color14",
    "color15",
)

TEMPLATE_OUTPUTS = {
    "hypr-colors.lua.tmpl": "hypr-colors.lua",
    "waybar-colors.css.tmpl": "waybar-colors.css",
    "popover-colors.css.tmpl": "popover-colors.css",
    "rofi-colors.rasi.tmpl": "rofi-colors.rasi",
    "kitty-colors.conf.tmpl": "kitty-colors.conf",
    "mako-config.tmpl": "mako-config",
    "swayosd-colors.css.tmpl": "swayosd-colors.css",
    "hyprlock-colors.conf.tmpl": "hyprlock-colors.conf",
    "gtk-colors.css.tmpl": "gtk-colors.css",
    "kde-colorscheme.colors.tmpl": "HyprActiveTheme.colors",
    "qt5ct-colors.conf.tmpl": "qt5ct-colors.conf",
    "qt6ct-colors.conf.tmpl": "qt6ct-colors.conf",
    "btop-theme.theme.tmpl": "hypr-active.theme",
    "rmpc-theme.ron.tmpl": "rmpc-theme.ron",
    "starship-palette.toml.tmpl": "starship-palette.toml",
    "firefox-colors.css.tmpl": "firefox-colors.css",
    "obsidian-theme.css.tmpl": "obsidian-theme.css",
    "spicetify-theme.css.tmpl": "spicetify-theme.css",
    "sddm-theme.conf.tmpl": "sddm-theme.conf",
    "colors.sh.tmpl": "colors.sh",
}

HEX_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
UNRESOLVED_RE = re.compile(r"\{\{[A-Za-z0-9_]+\}\}")
VALID_WALL_EXTS = {".png", ".jpg", ".jpeg", ".webp"}

HOME = Path.home()
CONFIG_HOME = Path(os.environ.get("XDG_CONFIG_HOME") or (HOME / ".config"))
DATA_HOME = Path(os.environ.get("XDG_DATA_HOME") or (HOME / ".local/share"))
STATE_HOME = Path(os.environ.get("XDG_STATE_HOME") or (HOME / ".local/state"))
CACHE_HOME = Path(os.environ.get("XDG_CACHE_HOME") or (HOME / ".cache"))

HYPR_DIR = CONFIG_HOME / "hypr"
THEMES_DIR = HYPR_DIR / "themes"
PALETTES_DIR = THEMES_DIR / "palettes"
TEMPLATES_DIR = THEMES_DIR / "templates"
CURRENT_DIR = THEMES_DIR / "current"

STATE_DIR = STATE_HOME / "hypr-theme"
STATE_FILE = STATE_DIR / "state.json"
LOCK_FILE = Path("/tmp/hypr-theme-switcher.lock")
BG_LOCK_FILE = Path("/tmp/hypr-theme-bg.lock")
SDDM_SYNC_DIR = Path("/var/lib/sddm-theme-sync")


def hex_to_rgb(value: str) -> tuple[int, int, int]:
    h = value.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def relative_luminance(value: str) -> float:
    def channel(c: int) -> float:
        s = c / 255.0
        return s / 12.92 if s <= 0.03928 else ((s + 0.055) / 1.055) ** 2.4

    r, g, b = hex_to_rgb(value)
    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)


def contrast_ratio(fg: str, bg: str) -> float:
    l1 = relative_luminance(fg)
    l2 = relative_luminance(bg)
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def atomic_write_text(dest: Path, content: str, mode: int = 0o644) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{dest.name}.", suffix=".tmp", dir=str(dest.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, dest)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def atomic_write_json(dest: Path, data: Any) -> None:
    atomic_write_text(dest, json.dumps(data, indent=2, ensure_ascii=False) + "\n")


def expand_path(raw: str) -> Path:
    if raw.startswith("~/"):
        return HOME / raw[2:]
    return Path(os.path.expandvars(raw)).expanduser()


def load_palette(theme_id: str) -> dict[str, Any]:
    path = PALETTES_DIR / f"{theme_id}.json"
    if not path.is_file():
        raise FileNotFoundError(f"Palette file not found: {path}")
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)

    for key in REQUIRED_METADATA_KEYS:
        val = data.get(key)
        if not isinstance(val, str) or not val.strip():
            raise ValueError(f"{theme_id}: missing or invalid metadata field '{key}'")

    if data["id"] != theme_id:
        raise ValueError(f"{theme_id}: palette 'id' mismatch ({data['id']})")

    for key in REQUIRED_COLOR_KEYS:
        val = data.get(key)
        if not isinstance(val, str) or not HEX_RE.match(val):
            raise ValueError(f"{theme_id}: invalid hex color for '{key}': {val!r}")

    ratio = contrast_ratio(data["on_accent"], data["accent_primary"])
    if ratio < 4.5:
        raise ValueError(
            f"{theme_id}: WCAG AA contrast failure between on_accent ({data['on_accent']}) "
            f"and accent_primary ({data['accent_primary']}): {ratio:.2f} < 4.5"
        )

    wall_dir = expand_path(data["wallpaper_dir"])
    if not wall_dir.is_dir():
        raise FileNotFoundError(f"{theme_id}: wallpaper_dir not found: {wall_dir}")

    default_wall = wall_dir / data["default_wallpaper"]
    if not default_wall.is_file():
        raise FileNotFoundError(f"{theme_id}: default_wallpaper not found: {default_wall}")

    return data


def load_all_palettes() -> dict[str, dict[str, Any]]:
    palettes: dict[str, dict[str, Any]] = {}
    for tid in THEME_ORDER:
        palettes[tid] = load_palette(tid)
    return palettes


def load_state() -> dict[str, Any]:
    if STATE_FILE.is_file():
        try:
            with STATE_FILE.open("r", encoding="utf-8") as fh:
                data = json.load(fh)
            if isinstance(data, dict):
                data.setdefault("active_theme", THEME_ORDER[0])
                data.setdefault("wallpapers", {})
                if not isinstance(data["wallpapers"], dict):
                    data["wallpapers"] = {}
                return data
        except Exception:
            pass
    return {
        "active_theme": THEME_ORDER[0],
        "wallpapers": {},
        "last_switched_at": "",
    }


def save_state(state: dict[str, Any]) -> None:
    state["last_switched_at"] = datetime.now(timezone.utc).isoformat(timespec="seconds")
    atomic_write_json(STATE_FILE, state)


def count_wallpapers(wall_dir: Path) -> int:
    if not wall_dir.is_dir():
        return 0
    return sum(
        1
        for entry in wall_dir.iterdir()
        if entry.is_file() and entry.suffix.lower() in VALID_WALL_EXTS
    )


def resolve_wallpaper(
    palette: dict[str, Any], state: dict[str, Any], keep_current: bool = False
) -> Path:
    if keep_current:
        cache_wall = CACHE_HOME / "current_wallpaper"
        if cache_wall.is_file():
            p = Path(cache_wall.read_text(encoding="utf-8").strip())
            if p.is_file():
                return p
    saved = state.get("wallpapers", {}).get(palette["id"])
    if isinstance(saved, str) and saved:
        sp = Path(saved)
        if sp.is_file():
            return sp
    return expand_path(palette["wallpaper_dir"]) / palette["default_wallpaper"]


def build_tokens(palette: dict[str, Any], wallpaper_path: Path) -> dict[str, str]:
    tokens: dict[str, str] = {}
    for key in REQUIRED_METADATA_KEYS:
        tokens[key] = str(palette[key])

    for key in REQUIRED_COLOR_KEYS:
        val = str(palette[key])
        bare = val.lstrip("#")
        r, g, b = hex_to_rgb(val)
        tokens[key] = val
        tokens[f"{key}_bare"] = bare
        tokens[f"{key}_bare_l"] = bare.lower()
        tokens[f"{key}_rgb"] = f"{r},{g},{b}"
        tokens[f"{key}_rgb_semi"] = f"{r};{g};{b}"

    tokens["wallpaper_path"] = str(wallpaper_path)
    tokens["sddm_background_filename"] = "wallpaper.jpg"
    tokens["sddm_sync_background"] = str(SDDM_SYNC_DIR / "wallpaper.jpg")
    return tokens


def render_template(tmpl_text: str, tokens: dict[str, str], tmpl_name: str) -> str:
    def repl(match: re.Match[str]) -> str:
        key = match.group(1)
        if key not in tokens:
            raise KeyError(f"{tmpl_name}: unknown template token '{{{{{key}}}}}'")
        return tokens[key]

    rendered = re.sub(r"\{\{([A-Za-z0-9_]+)\}\}", repl, tmpl_text)
    leftover = UNRESOLVED_RE.findall(rendered)
    if leftover:
        raise ValueError(f"{tmpl_name}: unresolved tokens {leftover}")
    if not rendered.strip():
        raise ValueError(f"{tmpl_name}: rendered output is empty")
    return rendered


def render_all_templates(
    palette: dict[str, Any], wallpaper_path: Path
) -> dict[str, str]:
    tokens = build_tokens(palette, wallpaper_path)
    outputs: dict[str, str] = {}
    for tmpl_name, out_name in TEMPLATE_OUTPUTS.items():
        tmpl_path = TEMPLATES_DIR / tmpl_name
        if not tmpl_path.is_file():
            raise FileNotFoundError(f"Missing template: {tmpl_path}")
        tmpl_text = tmpl_path.read_text(encoding="utf-8")
        outputs[out_name] = render_template(tmpl_text, tokens, tmpl_name)

    meta_palette = dict(palette)
    meta_palette["active_wallpaper"] = str(wallpaper_path)
    outputs["palette.json"] = json.dumps(meta_palette, indent=2, ensure_ascii=False) + "\n"
    return outputs


def stage_and_commit_current(rendered: dict[str, str]) -> None:
    THEMES_DIR.mkdir(parents=True, exist_ok=True)
    CURRENT_DIR.mkdir(parents=True, exist_ok=True)
    staging_dir = THEMES_DIR / f".staging-{os.getpid()}"
    if staging_dir.exists():
        shutil.rmtree(staging_dir)
    staging_dir.mkdir(parents=True, exist_ok=True)

    try:
        for fname, content in rendered.items():
            target = staging_dir / fname
            target.write_text(content, encoding="utf-8")
            os.chmod(target, 0o644)
        for fname in rendered:
            os.replace(staging_dir / fname, CURRENT_DIR / fname)
    finally:
        if staging_dir.exists():
            shutil.rmtree(staging_dir, ignore_errors=True)


def update_ini_key(path: Path, updates: dict[str, str], quote_values: bool = False) -> None:
    if not path.is_file():
        return
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    found: set[str] = set()
    new_lines: list[str] = []
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped.startswith(";") or stripped.startswith("["):
            new_lines.append(line)
            continue
        replaced = False
        for key, val in updates.items():
            m = re.match(rf"^(\s*{re.escape(key)}\s*=\s*)(.*)$", line.rstrip("\r\n"))
            if m:
                rendered_val = f'"{val}"' if quote_values else val
                nl = "\n" if line.endswith("\n") else ""
                new_lines.append(f"{m.group(1)}{rendered_val}{nl}")
                found.add(key)
                replaced = True
                break
        if not replaced:
            new_lines.append(line)
    for key, val in updates.items():
        if key not in found:
            rendered_val = f'"{val}"' if quote_values else val
            new_lines.append(f"{key}={rendered_val}\n")
    atomic_write_text(path, "".join(new_lines))


def update_xsettingsd(path: Path, icon_theme: str) -> None:
    if not path.is_file():
        return
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(r'^(Net/IconThemeName\s+)"[^"]*"', re.MULTILINE)
    if pattern.search(text):
        updated = pattern.sub(rf'\1"{icon_theme}"', text)
    else:
        updated = text.rstrip("\n") + f'\nNet/IconThemeName "{icon_theme}"\n'
    atomic_write_text(path, updated)


def update_kdeglobals(kde_path: Path, colors_text: str, palette: dict[str, Any]) -> None:
    if not kde_path.is_file():
        return

    # Parse color sections from rendered HyprActiveTheme.colors
    parsed_sections: dict[str, dict[str, str]] = {}
    cur_sec: str | None = None
    for raw_line in colors_text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            cur_sec = line
            parsed_sections.setdefault(cur_sec, {})
        elif "=" in line and cur_sec is not None:
            k, v = line.split("=", 1)
            parsed_sections[cur_sec][k.strip()] = v.strip()

    r, g, b = hex_to_rgb(palette["accent_primary"])
    accent_rgb = f"{r},{g},{b}"

    override_sections = {
        "[ColorEffects:Disabled]",
        "[ColorEffects:Inactive]",
        "[Colors:Button]",
        "[Colors:Complementary]",
        "[Colors:Header]",
        "[Colors:Header][Inactive]",
        "[Colors:Selection]",
        "[Colors:Tooltip]",
        "[Colors:View]",
        "[Colors:Window]",
    }

    lines = kde_path.read_text(encoding="utf-8").splitlines(keepends=True)
    out: list[str] = []
    sec: str | None = None
    seen_general_keys: set[str] = set()
    seen_icon_theme = False
    seen_wm_keys: set[str] = set()

    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            if sec == "[General]":
                for gk, gv in (
                    ("AccentColor", accent_rgb),
                    ("ColorScheme", "HyprActiveTheme"),
                    ("LastUsedCustomAccentColor", accent_rgb),
                ):
                    if gk not in seen_general_keys:
                        out.append(f"{gk}={gv}\n")
            elif sec == "[Icons]" and not seen_icon_theme:
                out.append(f"Theme={palette['papirus_icon_theme']}\n")
            sec = s
            out.append(line)
            continue

        if sec in override_sections and "=" in s and sec in parsed_sections:
            k = s.split("=", 1)[0].strip()
            if k in parsed_sections[sec]:
                out.append(f"{k}={parsed_sections[sec][k]}\n")
                continue
        elif sec == "[General]" and "=" in s:
            k = s.split("=", 1)[0].strip()
            if k in {"AccentColor", "LastUsedCustomAccentColor"}:
                out.append(f"{k}={accent_rgb}\n")
                seen_general_keys.add(k)
                continue
            if k == "ColorScheme":
                out.append("ColorScheme=HyprActiveTheme\n")
                seen_general_keys.add(k)
                continue
        elif sec == "[Icons]" and "=" in s:
            k = s.split("=", 1)[0].strip()
            if k == "Theme":
                out.append(f"Theme={palette['papirus_icon_theme']}\n")
                seen_icon_theme = True
                continue
        elif sec == "[WM]" and "=" in s and "[WM]" in parsed_sections:
            k = s.split("=", 1)[0].strip()
            if k in parsed_sections["[WM]"]:
                out.append(f"{k}={parsed_sections['[WM]'][k]}\n")
                seen_wm_keys.add(k)
                continue

        out.append(line)

    if sec == "[General]":
        for gk, gv in (
            ("AccentColor", accent_rgb),
            ("ColorScheme", "HyprActiveTheme"),
            ("LastUsedCustomAccentColor", accent_rgb),
        ):
            if gk not in seen_general_keys:
                out.append(f"{gk}={gv}\n")
    elif sec == "[Icons]" and not seen_icon_theme:
        out.append(f"Theme={palette['papirus_icon_theme']}\n")

    atomic_write_text(kde_path, "".join(out))


def update_starship(starship_path: Path, palette_block: str) -> None:
    if not starship_path.is_file():
        return
    text = starship_path.read_text(encoding="utf-8")
    text = re.sub(
        r'^palette\s*=\s*"[^"]*"',
        'palette = "hypr_active"',
        text,
        count=1,
        flags=re.MULTILINE,
    )
    begin_marker = "# BEGIN HYPR-THEME PALETTE"
    end_marker = "# END HYPR-THEME PALETTE"
    new_block = f"{begin_marker}\n{palette_block.rstrip()}\n{end_marker}\n"
    marker_re = re.compile(
        rf"{re.escape(begin_marker)}.*?{re.escape(end_marker)}\n?",
        re.DOTALL,
    )
    if marker_re.search(text):
        updated = marker_re.sub(new_block, text, count=1)
    else:
        # Replace legacy [palettes.noir_crimson] block if present
        legacy_re = re.compile(r"\[palettes\.[^\]]+\][\s\S]*\Z")
        if legacy_re.search(text):
            updated = legacy_re.sub(new_block, text, count=1)
        else:
            updated = text.rstrip("\n") + "\n\n" + new_block
    atomic_write_text(starship_path, updated)


def update_fastfetch(fastfetch_path: Path, palette: dict[str, Any]) -> None:
    if not fastfetch_path.is_file():
        return
    try:
        data = json.loads(fastfetch_path.read_text(encoding="utf-8"))
    except Exception:
        return

    modules = data.get("modules")
    if not isinstance(modules, list):
        return

    swatch_tokens = [
        palette["border_inactive"],
        palette["accent_muted"],
        palette["accent_primary"],
        palette["accent_hover"],
        palette["accent_bright"],
        palette["text_primary"],
        palette["text_secondary"],
    ]
    swatch_parts = []
    for idx, hex_color in enumerate(swatch_tokens):
        r, g, b = hex_to_rgb(hex_color)
        glyph = "󰮯 " if idx == 0 else "󰊠 "
        swatch_parts.append(f"\u001b[38;2;{r};{g};{b}m{glyph}")
    swatch_fmt = "".join(swatch_parts).rstrip()

    color_idx = 0
    for mod in modules:
        if not isinstance(mod, dict):
            continue
        if "keyColor" in mod:
            mod["keyColor"] = (
                palette["accent_primary"]
                if color_idx % 2 == 0
                else palette["accent_bright"]
            )
            color_idx += 1
        elif mod.get("type") == "custom" and "format" in mod:
            mod["format"] = swatch_fmt

    atomic_write_json(fastfetch_path, data)


def update_waybar_calendar(waybar_cfg_path: Path, palette: dict[str, Any]) -> None:
    if not waybar_cfg_path.is_file():
        return
    try:
        data = json.loads(waybar_cfg_path.read_text(encoding="utf-8"))
    except Exception:
        return
    bars = data if isinstance(data, list) else ([data] if isinstance(data, dict) else [])
    updated = False
    for bar in bars:
        if not isinstance(bar, dict):
            continue
        clock = bar.get("clock")
        if not isinstance(clock, dict):
            continue
        cal = clock.get("calendar")
        if not isinstance(cal, dict):
            continue
        fmt = cal.get("format")
        if not isinstance(fmt, dict):
            continue

        fmt["months"] = f"<span color='{palette['text_primary']}'><b>{{}}</b></span>"
        fmt["days"] = f"<span color='{palette['text_secondary']}'>{{}}</span>"
        fmt["weeks"] = f"<span color='{palette['text_muted']}'>W{{}}</span>"
        fmt["weekdays"] = f"<span color='{palette['accent_primary']}'><b>{{}}</b></span>"
        fmt["today"] = f"<span color='{palette['accent_bright']}'><b><u>{{}}</u></b></span>"
        updated = True
    if updated:
        atomic_write_json(waybar_cfg_path, data)


def update_vscode_settings(settings_path: Path, palette: dict[str, Any]) -> None:
    if not settings_path.is_file():
        return
    try:
        data = json.loads(settings_path.read_text(encoding="utf-8"))
    except Exception:
        return
    if not isinstance(data, dict):
        return

    data.setdefault("editor.fontFamily", "'JetBrainsMono Nerd Font', monospace")
    existing = data.get("workbench.colorCustomizations")
    if not isinstance(existing, dict):
        existing = {}

    # Preserve non-theme keys while ensuring consistent surface & accent overrides
    themed_overrides = {
        "focusBorder": palette["accent_primary"],
        "selection.background": palette["bg_selection"],
        "editor.background": palette["bg_base"],
        "editor.foreground": palette["text_primary"],
        "editorCursor.foreground": palette["accent_bright"],
        "editorLineNumber.foreground": palette["text_muted"],
        "editorLineNumber.activeForeground": palette["accent_bright"],
        "sideBar.background": palette["bg_surface"],
        "sideBar.foreground": palette["text_primary"],
        "sideBar.border": palette["border_inactive"],
        "activityBar.background": palette["bg_surface"],
        "activityBar.foreground": palette["accent_bright"],
        "activityBar.inactiveForeground": palette["text_muted"],
        "activityBar.border": palette["border_inactive"],
        "activityBarBadge.background": palette["accent_primary"],
        "activityBarBadge.foreground": palette["on_accent"],
        "titleBar.activeBackground": palette["bg_surface"],
        "titleBar.activeForeground": palette["text_primary"],
        "titleBar.border": palette["border_inactive"],
        "statusBar.background": palette["bg_surface"],
        "statusBar.foreground": palette["text_secondary"],
        "statusBar.border": palette["border_inactive"],
        "statusBar.debuggingBackground": palette["accent_primary"],
        "statusBar.debuggingForeground": palette["on_accent"],
        "tab.activeBackground": palette["bg_elevated"],
        "tab.activeForeground": palette["text_primary"],
        "tab.activeBorderTop": palette["accent_primary"],
        "tab.inactiveBackground": palette["bg_surface"],
        "tab.inactiveForeground": palette["text_secondary"],
        "editorGroupHeader.tabsBackground": palette["bg_surface"],
        "panel.background": palette["bg_base"],
        "panel.border": palette["border_inactive"],
        "panelTitle.activeBorder": palette["accent_primary"],
        "list.activeSelectionBackground": palette["bg_overlay"],
        "list.activeSelectionForeground": palette["text_primary"],
        "list.hoverBackground": palette["bg_elevated"],
        "button.background": palette["accent_primary"],
        "button.foreground": palette["on_accent"],
        "button.hoverBackground": palette["accent_hover"],
        "badge.background": palette["accent_primary"],
        "badge.foreground": palette["on_accent"],
        "terminal.background": palette["bg_base"],
        "terminal.foreground": palette["text_primary"],
    }
    existing.update(themed_overrides)
    data["workbench.colorCustomizations"] = existing
    atomic_write_json(settings_path, data)


def sync_firefox_colors(firefox_css: str) -> None:
    for base in (CONFIG_HOME / "mozilla/firefox", HOME / ".mozilla/firefox"):
        if not base.is_dir():
            continue
        for profile in base.glob("*.default-release"):
            if profile.is_dir():
                chrome_dir = profile / "chrome"
                chrome_dir.mkdir(parents=True, exist_ok=True)
                atomic_write_text(chrome_dir / "hypr-colors.css", firefox_css)


def sync_obsidian_snippets(obsidian_css: str) -> None:
    vaults: list[Path] = []
    obs_cfg = CONFIG_HOME / "obsidian/obsidian.json"
    if obs_cfg.is_file():
        try:
            data = json.loads(obs_cfg.read_text(encoding="utf-8"))
            for info in data.get("vaults", {}).values():
                vp = info.get("path")
                if isinstance(vp, str) and Path(vp).is_dir():
                    vaults.append(Path(vp))
        except Exception:
            pass
    default_vault = HOME / "Documents/Obsidian Vault"
    if not vaults and default_vault.is_dir():
        vaults.append(default_vault)

    for vault in vaults:
        obs_dir = vault / ".obsidian"
        if not obs_dir.is_dir():
            continue
        snippets_dir = obs_dir / "snippets"
        snippets_dir.mkdir(parents=True, exist_ok=True)
        atomic_write_text(snippets_dir / "hypr-theme.css", obsidian_css)

        app_json = obs_dir / "appearance.json"
        if app_json.is_file():
            try:
                app_data = json.loads(app_json.read_text(encoding="utf-8"))
            except Exception:
                app_data = {}
        else:
            app_data = {}
        if isinstance(app_data, dict):
            enabled = app_data.get("enabledCssSnippets")
            if not isinstance(enabled, list):
                enabled = []
            enabled = [s for s in enabled if s != "noir-crimson"]
            if "hypr-theme" not in enabled:
                enabled.append("hypr-theme")
            app_data["enabledCssSnippets"] = enabled
            atomic_write_json(app_json, app_data)


def write_hyprpaper_conf(wallpaper_path: Path) -> None:
    conf_text = (
        "# hyprpaper 0.8.4 configuration\n"
        "splash = false\n"
        "ipc = true\n\n"
        "wallpaper {\n"
        "    monitor =\n"
        f"    path = {wallpaper_path}\n"
        "    fit_mode = cover\n"
        "}\n"
    )
    atomic_write_text(HYPR_DIR / "hyprpaper.conf", conf_text)
    atomic_write_text(CACHE_HOME / "current_wallpaper", f"{wallpaper_path}\n")


def sync_rmpc_theme_files(palette: dict[str, Any], rmpc_ron: str) -> Path:
    """Atomically update both the per-theme and active rmpc theme files."""
    rmpc_themes_dir = CONFIG_HOME / "rmpc/themes"
    theme_file = rmpc_themes_dir / f"{palette['id']}.ron"
    active_file = rmpc_themes_dir / "hypr-active.ron"
    atomic_write_text(theme_file, rmpc_ron)
    atomic_write_text(active_file, rmpc_ron)
    return active_file


def reload_rmpc_theme(theme_path: Path) -> None:
    """Push theme live to any running rmpc instance without blocking."""
    if not (has_cmd("rmpc") and has_cmd("pgrep") and theme_path.is_file()):
        return
    chk = subprocess.run(
        ["pgrep", "-x", "rmpc"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    if chk.returncode != 0:
        return
    subprocess.Popen(
        ["rmpc", "remote", "set", "theme", str(theme_path)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def reload_hypr_panel_theme() -> None:
    """Push live theme reload to the resident hypr-panel daemon without blocking."""
    ctl_bin = shutil.which("hypr-panel-ctl") or str(HOME / ".local/bin/hypr-panel-ctl")
    if not os.access(ctl_bin, os.X_OK):
        return
    subprocess.Popen(
        [ctl_bin, "reload-theme"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def apply_stage1_files(
    palette: dict[str, Any], rendered: dict[str, str], wallpaper_path: Path, update_wall: bool
) -> None:
    atomic_write_text(CONFIG_HOME / "mako/config", rendered["mako-config"])
    sync_rmpc_theme_files(palette, rendered["rmpc-theme.ron"])
    update_waybar_calendar(CONFIG_HOME / "waybar/config.jsonc", palette)
    if update_wall:
        write_hyprpaper_conf(wallpaper_path)


def apply_stage2_files(palette: dict[str, Any], rendered: dict[str, str]) -> None:
    # Direct rendered targets
    atomic_write_text(
        DATA_HOME / "color-schemes/HyprActiveTheme.colors",
        rendered["HyprActiveTheme.colors"],
    )
    atomic_write_text(
        CONFIG_HOME / "qt5ct/colors/hypr-active.conf", rendered["qt5ct-colors.conf"]
    )
    atomic_write_text(
        CONFIG_HOME / "qt6ct/colors/hypr-active.conf", rendered["qt6ct-colors.conf"]
    )
    atomic_write_text(
        CONFIG_HOME / "btop/themes/hypr-active.theme", rendered["hypr-active.theme"]
    )
    sync_rmpc_theme_files(palette, rendered["rmpc-theme.ron"])

    # GTK2 / GTK3 / GTK4 / XSettings / Qt5ct / Qt6ct / KDE
    icon_theme = palette["papirus_icon_theme"]
    update_ini_key(HOME / ".gtkrc-2.0", {"gtk-icon-theme-name": icon_theme}, quote_values=True)
    update_ini_key(CONFIG_HOME / "gtk-3.0/settings.ini", {"gtk-icon-theme-name": icon_theme})
    update_ini_key(CONFIG_HOME / "gtk-4.0/settings.ini", {"gtk-icon-theme-name": icon_theme})
    update_xsettingsd(CONFIG_HOME / "xsettingsd/xsettingsd.conf", icon_theme)
    update_ini_key(
        CONFIG_HOME / "qt5ct/qt5ct.conf",
        {
            "color_scheme_path": str(CONFIG_HOME / "qt5ct/colors/hypr-active.conf"),
            "icon_theme": icon_theme,
        },
    )
    update_ini_key(
        CONFIG_HOME / "qt6ct/qt6ct.conf",
        {
            "color_scheme_path": str(CONFIG_HOME / "qt6ct/colors/hypr-active.conf"),
            "icon_theme": icon_theme,
        },
    )
    update_kdeglobals(
        CONFIG_HOME / "kdeglobals", rendered["HyprActiveTheme.colors"], palette
    )

    # CLI & Desktop apps
    update_starship(CONFIG_HOME / "starship.toml", rendered["starship-palette.toml"])
    update_fastfetch(CONFIG_HOME / "fastfetch/config.jsonc", palette)
    for editor_settings in (
        CONFIG_HOME / "Code/User/settings.json",
        CONFIG_HOME / "Code - OSS/User/settings.json",
        CONFIG_HOME / "VSCodium/User/settings.json",
    ):
        update_vscode_settings(editor_settings, palette)
    sync_firefox_colors(rendered["firefox-colors.css"])
    sync_obsidian_snippets(rendered["obsidian-theme.css"])


def apply_target_files(
    palette: dict[str, Any], rendered: dict[str, str], wallpaper_path: Path, update_wall: bool
) -> None:
    apply_stage1_files(palette, rendered, wallpaper_path, update_wall)
    apply_stage2_files(palette, rendered)


def has_cmd(name: str) -> bool:
    return shutil.which(name) is not None


def get_hyprland_env() -> dict[str, str] | None:
    """Return an environment dict containing a live HYPRLAND_INSTANCE_SIGNATURE, or None."""
    if not has_cmd("hyprctl"):
        return None
    runtime_base = Path(
        os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    ) / "hypr"
    sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "").strip()
    if sig and (runtime_base / sig / ".socket.sock").is_socket():
        return os.environ.copy()

    if not runtime_base.is_dir():
        return None

    candidates: list[tuple[float, str]] = []
    for entry in runtime_base.iterdir():
        if entry.is_dir() and (entry / ".socket.sock").is_socket():
            try:
                candidates.append((entry.stat().st_mtime, entry.name))
            except OSError:
                continue
    if not candidates:
        return None
    candidates.sort(key=lambda item: item[0], reverse=True)
    env = os.environ.copy()
    env["HYPRLAND_INSTANCE_SIGNATURE"] = candidates[0][1]
    return env


def apply_hyprland_borders(palette: dict[str, Any], hypr_env: dict[str, str]) -> None:
    """Push live window border and shadow colors via Hyprland Lua eval IPC."""
    s_start = palette["border_active_start"].lstrip("#").lower()
    s_end = palette["border_active_end"].lstrip("#").lower()
    s_inact = palette["border_inactive"].lstrip("#").lower()
    s_shadow = palette["shadow_color"].lstrip("#").lower()

    lua_code = (
        'hl.config({ general = { col = { '
        f'active_border = {{ colors = {{ "rgba({s_start}ff)", "rgba({s_end}ff)" }}, angle = 45 }}, '
        f'inactive_border = "rgba({s_inact}ff)" '
        '} }, '
        f'decoration = {{ shadow = {{ color = "rgba({s_shadow}ff)" }} }}, '
        'group = { col = { '
        f'border_active = "rgba({s_start}ff)", '
        f'border_inactive = "rgba({s_inact}ff)" '
        '} } })'
    )
    res = subprocess.run(
        ["hyprctl", "eval", lua_code],
        env=hypr_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=1.5,
        check=False,
    )
    if res.returncode == 0 and res.stdout.strip() == "ok":
        return

    # Legacy non-Lua Hyprland fallback
    batch = (
        f"keyword general:col.active_border rgba({s_start}ff) rgba({s_end}ff) 45deg ; "
        f"keyword general:col.inactive_border rgba({s_inact}ff) ; "
        f"keyword decoration:shadow:color rgba({s_shadow}ff) ; "
        f"keyword group:col.border_active rgba({s_start}ff) ; "
        f"keyword group:col.border_inactive rgba({s_inact}ff)"
    )
    fb = subprocess.run(
        ["hyprctl", "--batch", batch],
        env=hypr_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=1.5,
        check=False,
    )
    fb_lines = [ln.strip() for ln in fb.stdout.splitlines() if ln.strip()]
    if fb.returncode == 0 and fb_lines and all(ln == "ok" for ln in fb_lines):
        return

    print(
        f"Error: failed to update Hyprland borders live: "
        f"eval=(rc={res.returncode}, out={res.stdout.strip()!r}, err={res.stderr.strip()!r}); "
        f"batch=(rc={fb.returncode}, out={fb.stdout.strip()!r}, err={fb.stderr.strip()!r})",
        file=sys.stderr,
    )


def get_hyprpaper_rss_kb() -> tuple[int | None, int]:
    """Return (pid, rss_kb) for running hyprpaper process, or (None, 0)."""
    res = subprocess.run(
        ["pgrep", "-x", "hyprpaper"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return None, 0
    try:
        pid = int(res.stdout.strip().splitlines()[0])
        statm = Path(f"/proc/{pid}/statm").read_text(encoding="utf-8").split()
        rss_kb = (int(statm[1]) * os.sysconf("SC_PAGE_SIZE")) // 1024
        return pid, rss_kb
    except Exception:
        return None, 0


def get_hyprpaper_rss_limit_kb() -> int:
    """Use 600 MiB ceiling on >=16 GiB RAM desktops and 210 MiB on 8 GiB laptops."""
    try:
        for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
            if line.startswith("MemTotal:"):
                mem_kb = int(line.split()[1])
                return 600 * 1024 if mem_kb >= 15 * 1024 * 1024 else 210 * 1024
    except Exception:
        pass
    return 210 * 1024


def detect_wall_backend() -> str:
    if has_cmd("awww") and has_cmd("awww-daemon"):
        return "awww"
    if has_cmd("swww") and has_cmd("swww-daemon"):
        return "swww"
    return "hyprpaper"


def get_monitor_layout_and_fps(
    hypr_env: dict[str, str] | None,
) -> tuple[list[dict[str, Any]], int]:
    if hypr_env is None or not has_cmd("hyprctl"):
        return [], 60
    mon_res = subprocess.run(
        ["hyprctl", "monitors", "-j"],
        env=hypr_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=1.5,
        check=False,
    )
    monitors: list[dict[str, Any]] = []
    max_hz = 60.0
    if mon_res.returncode == 0 and mon_res.stdout.strip():
        try:
            for item in json.loads(mon_res.stdout):
                if isinstance(item, dict) and item.get("name"):
                    monitors.append(item)
                    hz = float(item.get("refreshRate") or 60.0)
                    if hz > max_hz:
                        max_hz = hz
        except Exception:
            pass
    fps = max(60, min(240, int(round(max_hz))))
    return monitors, fps


def _get_cursor_pos(hypr_env: dict[str, str]) -> tuple[float, float] | None:
    if not has_cmd("hyprctl"):
        return None
    res = subprocess.run(
        ["hyprctl", "cursorpos", "-j"],
        env=hypr_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=1.0,
        check=False,
    )
    if res.returncode == 0 and res.stdout.strip():
        try:
            data = json.loads(res.stdout)
            return float(data["x"]), float(data["y"])
        except Exception:
            pass
    return None


def apply_hyprpaper_ipc(
    wallpaper_path: Path,
    hypr_env: dict[str, str] | None = None,
    monitors: list[dict[str, Any]] | None = None,
    non_blocking: bool = False,
) -> None:
    if hypr_env is None:
        hypr_env = get_hyprland_env()
    if hypr_env is None:
        return
    hp_pid, rss_kb = get_hyprpaper_rss_kb()
    if hp_pid is None:
        subprocess.Popen(
            ["hyprpaper"],
            env=hypr_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return

    # Hyprpaper 0.8.x caches decoded buffers in heap/Mesa across switches;
    # recycle cleanly when RSS exceeds the RAM-scaled threshold.
    if rss_kb > get_hyprpaper_rss_limit_kb():
        import time

        subprocess.run(
            ["pkill", "-TERM", "-x", "hyprpaper"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        deadline = time.monotonic() + 0.25
        while time.monotonic() < deadline:
            chk = subprocess.run(
                ["pgrep", "-x", "hyprpaper"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if chk.returncode != 0:
                break
            time.sleep(0.005)
        subprocess.Popen(
            ["hyprpaper"],
            env=hypr_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return

    if monitors is None:
        monitors, _ = get_monitor_layout_and_fps(hypr_env)

    mon_names = [str(m["name"]) for m in monitors if isinstance(m.get("name"), str) and m.get("name")]

    if non_blocking and mon_names:
        for mon in mon_names:
            subprocess.Popen(
                ["hyprctl", "hyprpaper", "wallpaper", f"{mon},{wallpaper_path},cover"],
                env=hypr_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        return

    applied = False
    for mon in mon_names:
        res = subprocess.run(
            ["hyprctl", "hyprpaper", "wallpaper", f"{mon},{wallpaper_path},cover"],
            env=hypr_env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if res.returncode == 0:
            applied = True
    if not applied:
        if non_blocking:
            subprocess.Popen(
                ["hyprctl", "hyprpaper", "wallpaper", f",{wallpaper_path},cover"],
                env=hypr_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        else:
            subprocess.run(
                ["hyprctl", "hyprpaper", "wallpaper", f",{wallpaper_path},cover"],
                env=hypr_env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )


def apply_wallpaper_transition(
    wallpaper_path: Path,
    hypr_env: dict[str, str] | None = None,
    monitors: list[dict[str, Any]] | None = None,
    fps: int | None = None,
    non_blocking: bool = True,
) -> None:
    if hypr_env is None:
        hypr_env = get_hyprland_env()
    if hypr_env is None:
        return
    if monitors is None or fps is None:
        monitors, fps = get_monitor_layout_and_fps(hypr_env)

    backend = detect_wall_backend()
    if backend in ("awww", "swww"):
        import time

        daemon = f"{backend}-daemon"
        subprocess.run(
            ["pkill", "-TERM", "-x", "hyprpaper"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        running = (
            subprocess.run(
                ["pgrep", "-x", daemon],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            ).returncode
            == 0
        )
        if not running:
            subprocess.Popen(
                [daemon],
                env=hypr_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        deadline = time.monotonic() + 1.5
        while time.monotonic() < deadline:
            chk = subprocess.run(
                [backend, "query"],
                env=hypr_env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if chk.returncode == 0:
                break
            time.sleep(0.02)

        cursor = _get_cursor_pos(hypr_env)
        cursor_mon: str | None = None
        cursor_norm = (0.5, 0.5)
        if cursor is not None and monitors:
            cx, cy = cursor
            for mon in monitors:
                mx = float(mon.get("x") or 0)
                my = float(mon.get("y") or 0)
                mw = max(1.0, float(mon.get("width") or 1920))
                mh = max(1.0, float(mon.get("height") or 1080))
                if mx <= cx < mx + mw and my <= cy < my + mh:
                    cursor_mon = str(mon["name"])
                    nx = max(0.02, min(0.98, (cx - mx) / mw))
                    ny = max(0.02, min(0.98, 1.0 - (cy - my) / mh))
                    cursor_norm = (nx, ny)
                    break

        if cursor_mon is None and len(monitors) == 1:
            cursor_mon = str(monitors[0]["name"])

        cmds: list[list[str]] = []
        if monitors:
            for mon in monitors:
                mname = str(mon["name"])
                if cursor_mon and mname == cursor_mon:
                    cmds.append(
                        [
                            backend,
                            "img",
                            str(wallpaper_path),
                            "-o",
                            mname,
                            "--transition-type",
                            "grow",
                            "--transition-pos",
                            f"{cursor_norm[0]:.3f},{cursor_norm[1]:.3f}",
                            "--transition-bezier",
                            ".22,1,.36,1",
                            "--transition-duration",
                            "0.50",
                            "--transition-fps",
                            str(fps),
                        ]
                    )
                else:
                    cmds.append(
                        [
                            backend,
                            "img",
                            str(wallpaper_path),
                            "-o",
                            mname,
                            "--transition-type",
                            "fade",
                            "--transition-bezier",
                            ".22,1,.36,1",
                            "--transition-duration",
                            "0.50",
                            "--transition-fps",
                            str(fps),
                        ]
                    )
        else:
            cmds.append(
                [
                    backend,
                    "img",
                    str(wallpaper_path),
                    "--transition-type",
                    "fade",
                    "--transition-bezier",
                    ".22,1,.36,1",
                    "--transition-duration",
                    "0.50",
                    "--transition-fps",
                    str(fps),
                ]
            )

        procs = [
            subprocess.Popen(
                cmd,
                env=hypr_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            for cmd in cmds
        ]
        if not non_blocking:
            for p in procs:
                try:
                    p.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    pass
        return

    apply_hyprpaper_ipc(
        wallpaper_path,
        hypr_env=hypr_env,
        monitors=monitors,
        non_blocking=non_blocking,
    )


def _reload_waybar_and_swayosd() -> None:
    has_wayland = bool(os.environ.get("WAYLAND_DISPLAY"))
    if not (has_wayland and has_cmd("pgrep") and has_cmd("pkill")):
        return

    restart_targets: list[str] = []
    for proc_name in ("waybar", "swayosd-server"):
        if not has_cmd(proc_name):
            continue
        is_running = (
            subprocess.run(
                ["pgrep", "-x", proc_name],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            ).returncode
            == 0
        )
        if is_running:
            subprocess.run(
                ["pkill", "-TERM", "-x", proc_name],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            restart_targets.append(proc_name)

    if restart_targets:
        import time

        deadline = time.monotonic() + 1.5
        pending = list(restart_targets)
        while pending and time.monotonic() < deadline:
            still_alive: list[str] = []
            for proc_name in pending:
                chk = subprocess.run(
                    ["pgrep", "-x", proc_name],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
                if chk.returncode == 0:
                    still_alive.append(proc_name)
            pending = still_alive
            if pending:
                time.sleep(0.01)

        if pending:
            for proc_name in pending:
                subprocess.run(
                    ["pkill", "-KILL", "-x", proc_name],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
            time.sleep(0.05)

        for proc_name in restart_targets:
            proc_env = None
            if proc_name == "swayosd-server":
                proc_env = {**os.environ, "GSK_RENDERER": "cairo", "GDK_DISABLE": "vulkan,gl"}
            subprocess.Popen(
                [proc_name],
                env=proc_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )


def run_stage1_sweep(
    palette: dict[str, Any], wallpaper_path: Path, update_wall: bool
) -> None:
    """t=0 ms non-blocking visual sweep: wallpaper transition, Hyprland borders, Kitty SIGUSR1, Mako."""
    hypr_env = get_hyprland_env()
    if hypr_env is not None:
        if update_wall:
            apply_wallpaper_transition(wallpaper_path, hypr_env=hypr_env, non_blocking=True)
        apply_hyprland_borders(palette, hypr_env)

    if has_cmd("pkill"):
        subprocess.Popen(
            ["pkill", "-USR1", "-x", "kitty"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    if has_cmd("makoctl"):
        subprocess.Popen(
            ["makoctl", "reload"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    reload_rmpc_theme(CONFIG_HOME / "rmpc/themes/hypr-active.ron")
    reload_hypr_panel_theme()


def _sync_toolkit_and_desktop_hooks(palette: dict[str, Any]) -> None:
    procs: list[subprocess.Popen[bytes]] = []

    def spawn(cmd: list[str]) -> None:
        procs.append(
            subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        )

    if has_cmd("pkill"):
        spawn(["pkill", "-HUP", "-x", "xsettingsd"])

    if has_cmd("gsettings") and os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        spawn(
            [
                "gsettings",
                "set",
                "org.gnome.desktop.interface",
                "icon-theme",
                palette["papirus_icon_theme"],
            ]
        )

    flatpak_global = DATA_HOME / "flatpak/overrides/global"
    needs_flatpak_override = True
    if flatpak_global.is_file():
        try:
            if "xdg-config/hypr/themes/current:ro" in flatpak_global.read_text(
                encoding="utf-8", errors="ignore"
            ):
                needs_flatpak_override = False
        except OSError:
            pass
    if needs_flatpak_override and has_cmd("flatpak"):
        spawn(
            [
                "flatpak",
                "override",
                "--user",
                "--filesystem=xdg-config/gtk-3.0:ro",
                "--filesystem=xdg-config/gtk-4.0:ro",
                "--filesystem=xdg-config/hypr/themes/current:ro",
                "--env=GTK_THEME=adw-gtk3-dark",
            ]
        )

    for proc in procs:
        try:
            proc.wait(timeout=1.5)
        except subprocess.TimeoutExpired:
            proc.kill()


def reload_live_desktop(
    palette: dict[str, Any], wallpaper_path: Path, update_wall: bool
) -> None:
    run_stage1_sweep(palette, wallpaper_path, update_wall)
    _reload_waybar_and_swayosd()
    _sync_toolkit_and_desktop_hooks(palette)


def spawn_bg_worker(
    theme_id: str,
    wallpaper_path: Path,
    only_sddm: bool = False,
    is_restore: bool = False,
    force_spotify: bool = False,
) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    log_path = STATE_DIR / "bg-sync.log"
    mode = "a"
    try:
        if log_path.is_file() and log_path.stat().st_size > 262144:
            mode = "w"
    except OSError:
        pass

    cmd = [
        sys.executable,
        str(Path(__file__).resolve()),
        "--bg-worker",
        "--bg-theme",
        theme_id,
        "--bg-wall",
        str(wallpaper_path),
    ]
    if only_sddm:
        cmd.append("--bg-only-sddm")
    if is_restore:
        cmd.append("--bg-restore")
    if force_spotify:
        cmd.append("--bg-force-spotify")

    log_fh = log_path.open(mode, encoding="utf-8")
    try:
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=log_fh,
            stderr=log_fh,
            start_new_session=True,
            close_fds=True,
        )
    finally:
        log_fh.close()


def run_bg_worker(
    theme_id: str,
    wallpaper_raw: str,
    only_sddm: bool,
    is_restore: bool,
    force_spotify: bool,
) -> int:
    with BG_LOCK_FILE.open("w", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        palette = load_palette(theme_id)
        wallpaper_path = Path(wallpaper_raw)
        rendered = render_all_templates(palette, wallpaper_path)

        if not only_sddm:
            if not is_restore:
                _reload_waybar_and_swayosd()
            apply_stage2_files(palette, rendered)
            _sync_toolkit_and_desktop_hooks(palette)
            sync_spicetify(
                palette,
                apply=True,
                no_restart=is_restore,
                force=force_spotify,
            )

        sync_sddm(
            palette,
            rendered["sddm-theme.conf"],
            wallpaper_path,
            explicit=False,
        )
    return 0


def render_spicetify_color_ini(palette: dict[str, Any]) -> str:
    """Render the [hypr-sync] Spicetify color.ini scheme from an SSOT palette."""
    mapping = [
        ("text", palette["text_primary"]),
        ("subtext", palette["text_secondary"]),
        ("main", palette["bg_base"]),
        ("main-elevated", palette["bg_surface"]),
        ("highlight", palette["bg_overlay"]),
        ("highlight-elevated", palette["bg_selection"]),
        ("sidebar", palette["bg_surface"]),
        ("player", palette["bg_surface"]),
        ("card", palette["bg_elevated"]),
        ("shadow", palette["shadow_color"]),
        ("selected-row", palette["accent_bright"]),
        ("button", palette["accent_primary"]),
        ("button-active", palette["accent_hover"]),
        ("button-disabled", palette["bg_selection"]),
        ("tab-active", palette["bg_overlay"]),
        ("notification", palette["accent_muted"]),
        ("notification-error", palette["status_err"]),
        ("misc", palette["text_muted"]),
        ("border", palette["border_inactive"]),
        ("on-accent", palette["on_accent"]),
    ]
    lines = [
        f"; Auto-generated by ~/.config/hypr/scripts/theme-engine.py — Active: {palette['display_name']} ({palette['id']})",
        "[hypr-sync]",
    ]
    for key, raw_hex in mapping:
        bare = str(raw_hex).lstrip("#").upper()
        if not re.fullmatch(r"[0-9A-F]{6}", bare):
            raise ValueError(f"{palette['id']}: invalid Spicetify hex for '{key}': {raw_hex!r}")
        lines.append(f"{key:<19}= {bare}")
    return "\n".join(lines) + "\n"


def _spicetify_xpui_uses_hypr_sync(xpui_cfg: Path) -> bool:
    if not xpui_cfg.is_file():
        return False
    try:
        cur_theme = ""
        cur_scheme = ""
        for raw_line in xpui_cfg.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = raw_line.strip()
            if not s or s.startswith("#") or s.startswith(";") or s.startswith("[") or "=" not in s:
                continue
            k, v = (part.strip() for part in s.split("=", 1))
            if k == "current_theme":
                cur_theme = v
            elif k == "color_scheme":
                cur_scheme = v
        return cur_theme == "hypr-sync" and cur_scheme == "hypr-sync"
    except OSError:
        return False


def sync_spicetify(
    palette: dict[str, Any],
    apply: bool = True,
    no_restart: bool = False,
    force: bool = False,
) -> None:
    """Atomically update Spicetify hypr-sync color.ini and spawn detached sync if installed."""
    spicetify_dir = CONFIG_HOME / "spicetify"
    spicetify_bin = shutil.which("spicetify") or str(HOME / ".spicetify/spicetify")
    if not spicetify_dir.is_dir() or not os.access(spicetify_bin, os.X_OK):
        return

    theme_dir = spicetify_dir / "Themes/hypr-sync"
    theme_dir.mkdir(parents=True, exist_ok=True)
    color_ini_path = theme_dir / "color.ini"
    color_ini = render_spicetify_color_ini(palette)

    unchanged = False
    if color_ini_path.is_file():
        try:
            unchanged = color_ini_path.read_text(encoding="utf-8") == color_ini
        except OSError:
            unchanged = False

    if not unchanged:
        atomic_write_text(color_ini_path, color_ini)

    if not apply:
        return

    if (
        no_restart
        and unchanged
        and _spicetify_xpui_uses_hypr_sync(spicetify_dir / "config-xpui.ini")
        and not force
    ):
        return

    sync_script = HYPR_DIR / "scripts/spicetify-sync.sh"
    if not sync_script.is_file():
        return

    cmd = [str(sync_script)]
    if no_restart:
        cmd.append("--no-restart")

    subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
        close_fds=True,
    )


def prepare_sddm_wallpaper(src: Path, dest_tmp: Path) -> bool:
    """Downscale and encode SDDM background to <=1920x1080 JPEG without touching src."""
    try:
        from PIL import Image, ImageOps  # type: ignore

        with Image.open(src) as raw_im:
            im = ImageOps.exif_transpose(raw_im)
            has_alpha = im.mode in ("RGBA", "LA") or (
                im.mode == "P" and "transparency" in im.info
            )
            if has_alpha:
                rgba = im.convert("RGBA")
                bg = Image.new("RGB", rgba.size, (0, 0, 0))
                bg.paste(rgba, mask=rgba.getchannel("A"))
                im = bg
            elif im.mode != "RGB":
                im = im.convert("RGB")
            im.thumbnail((1920, 1080), Image.Resampling.LANCZOS)
            im.save(
                dest_tmp,
                format="JPEG",
                quality=90,
                optimize=True,
                progressive=False,
            )
        if dest_tmp.is_file() and dest_tmp.stat().st_size > 0:
            return True
    except Exception:
        pass

    img_bin = shutil.which("magick") or shutil.which("convert")
    if img_bin:
        try:
            res = subprocess.run(
                [
                    img_bin,
                    str(src),
                    "-auto-orient",
                    "-resize",
                    "1920x1080>",
                    "-background",
                    "black",
                    "-alpha",
                    "remove",
                    "-alpha",
                    "off",
                    "-strip",
                    "-quality",
                    "90",
                    f"jpg:{dest_tmp}",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=15,
                check=False,
            )
            if res.returncode == 0 and dest_tmp.is_file() and dest_tmp.stat().st_size > 0:
                return True
        except Exception:
            pass

    ffmpeg_bin = shutil.which("ffmpeg")
    if ffmpeg_bin:
        try:
            res = subprocess.run(
                [
                    ffmpeg_bin,
                    "-y",
                    "-v",
                    "error",
                    "-i",
                    str(src),
                    "-vf",
                    "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease",
                    "-frames:v",
                    "1",
                    "-q:v",
                    "3",
                    "-f",
                    "image2",
                    "-c:v",
                    "mjpeg",
                    str(dest_tmp),
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=15,
                check=False,
            )
            if res.returncode == 0 and dest_tmp.is_file() and dest_tmp.stat().st_size > 0:
                return True
        except Exception:
            pass

    return False


def sync_sddm(
    palette: dict[str, Any], sddm_conf: str, wallpaper_path: Path, explicit: bool = False
) -> None:
    if not (SDDM_SYNC_DIR.is_dir() and os.access(SDDM_SYNC_DIR, os.W_OK | os.X_OK)):
        if explicit:
            print(
                f"SDDM sync skipped: {SDDM_SYNC_DIR} is missing or not writable "
                "(run 'sudo ~/dotfiles/scripts/install-sddm.sh' once)."
            )
        return

    fd, tmp_wall_name = tempfile.mkstemp(
        prefix=".wallpaper.", suffix=".tmp", dir=str(SDDM_SYNC_DIR)
    )
    os.close(fd)
    tmp_wall_path = Path(tmp_wall_name)

    try:
        if prepare_sddm_wallpaper(wallpaper_path, tmp_wall_path):
            bg_name = "wallpaper.jpg"
        else:
            ext = wallpaper_path.suffix.lower() or ".png"
            bg_name = f"wallpaper{ext}"
            with wallpaper_path.open("rb") as src_fh, tmp_wall_path.open("wb") as dst_fh:
                shutil.copyfileobj(src_fh, dst_fh)
        bg_dest = SDDM_SYNC_DIR / bg_name
        os.chmod(tmp_wall_path, 0o644)
        os.replace(tmp_wall_path, bg_dest)
    except Exception:
        try:
            tmp_wall_path.unlink()
        except OSError:
            pass
        raise

    for stale in SDDM_SYNC_DIR.glob("wallpaper.*"):
        if stale.name != bg_name and stale.is_file():
            try:
                stale.unlink()
            except OSError:
                pass

    conf_dest = SDDM_SYNC_DIR / "theme.conf"
    conf_text = re.sub(
        r"^Background=.*$",
        f"Background={bg_dest}",
        sddm_conf,
        count=1,
        flags=re.MULTILINE,
    )
    atomic_write_text(conf_dest, conf_text, mode=0o644)
    if explicit:
        print(f"Synced SDDM theme ({palette['display_name']}) + background {bg_name}")


def send_theme_notification(palette: dict[str, Any], wallpaper_path: Path) -> None:
    if has_cmd("notify-send"):
        subprocess.Popen(
            [
                "notify-send",
                "-a",
                "Hyprland Theme",
                "-i",
                str(wallpaper_path),
                palette["display_name"],
                palette["tagline"],
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def handle_set_wallpaper(wall_arg: str, notify: bool) -> int:
    wall_path = Path(wall_arg).expanduser().resolve()
    if not wall_path.is_file():
        print(f"Error: wallpaper not found: {wall_arg}", file=sys.stderr)
        return 1

    state = load_state()
    active_id = state.get("active_theme") or THEME_ORDER[0]
    if active_id not in THEME_ORDER:
        active_id = THEME_ORDER[0]
    palette = load_palette(active_id)

    # t=0 ms: kick off wallpaper transition immediately before disk writes finish
    hypr_env = get_hyprland_env()
    if hypr_env is not None:
        apply_wallpaper_transition(wall_path, hypr_env=hypr_env, non_blocking=True)

    state.setdefault("wallpapers", {})[active_id] = str(wall_path)
    rendered = render_all_templates(palette, wall_path)
    stage_and_commit_current(rendered)
    write_hyprpaper_conf(wall_path)
    save_state(state)

    if notify and has_cmd("notify-send"):
        subprocess.Popen(
            [
                "notify-send",
                "-a",
                "Wallpaper",
                "-i",
                str(wall_path),
                "Wallpaper Updated",
                wall_path.name,
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    spawn_bg_worker(active_id, wall_path, only_sddm=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Atomic multi-theme switcher for Hyprland."
    )
    parser.add_argument("theme_id", nargs="?", help="Target theme ID")
    parser.add_argument("--next", action="store_true", help="Switch to next theme")
    parser.add_argument("--prev", action="store_true", help="Switch to previous theme")
    parser.add_argument("--current", action="store_true", help="Print active theme ID")
    parser.add_argument("--list", action="store_true", help="List available themes")
    parser.add_argument(
        "--no-wallpaper",
        action="store_true",
        help="Switch UI palette while keeping the current wallpaper",
    )
    parser.add_argument(
        "--restore",
        action="store_true",
        help="Silently restore saved theme & wallpaper at login",
    )
    parser.add_argument(
        "--init",
        action="store_true",
        help="Non-GUI initialization of current/ and state.json",
    )
    parser.add_argument(
        "--set-wallpaper",
        metavar="PATH",
        help="Apply wallpaper under the active theme and update hyprpaper/hyprlock",
    )
    parser.add_argument(
        "--with-spotify",
        action="store_true",
        help="Sync Spicetify marketplace CSS snippet",
    )
    parser.add_argument(
        "--force-spotify",
        action="store_true",
        help="Reload Spotify even if actively playing (requires --with-spotify)",
    )
    parser.add_argument(
        "--sync-sddm",
        action="store_true",
        help="Sync SDDM hypr-sync theme & wallpaper via /var/lib/sddm-theme-sync (automatic when installed)",
    )
    parser.add_argument(
        "--notify",
        action="store_true",
        help="Send a desktop notification after applying the theme",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate schemas, wallpapers, and template renders without writing live files",
    )
    parser.add_argument("--bg-worker", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--bg-theme", default="", help=argparse.SUPPRESS)
    parser.add_argument("--bg-wall", default="", help=argparse.SUPPRESS)
    parser.add_argument("--bg-only-sddm", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--bg-restore", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--bg-force-spotify", action="store_true", help=argparse.SUPPRESS)

    args = parser.parse_args()

    if args.bg_worker:
        return run_bg_worker(
            args.bg_theme,
            args.bg_wall,
            args.bg_only_sddm,
            args.bg_restore,
            args.bg_force_spotify,
        )

    if args.current:
        state = load_state()
        print(state.get("active_theme", THEME_ORDER[0]))
        return 0

    if args.list:
        state = load_state()
        active = state.get("active_theme", THEME_ORDER[0])
        for tid in THEME_ORDER:
            pal = load_palette(tid)
            wcount = count_wallpapers(expand_path(pal["wallpaper_dir"]))
            marker = "*" if tid == active else "-"
            print(f"{tid}\t{pal['display_name']}\t{pal['tagline']}\t{wcount}\t{marker}")
        return 0

    with LOCK_FILE.open("w", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)

        if args.set_wallpaper:
            return handle_set_wallpaper(args.set_wallpaper, args.notify)

        state = load_state()
        current_id = state.get("active_theme", THEME_ORDER[0])
        if current_id not in THEME_ORDER:
            current_id = THEME_ORDER[0]

        if args.next and args.prev:
            print("Error: --next and --prev are mutually exclusive", file=sys.stderr)
            return 2

        if args.next:
            target_id = THEME_ORDER[(THEME_ORDER.index(current_id) + 1) % len(THEME_ORDER)]
        elif args.prev:
            target_id = THEME_ORDER[(THEME_ORDER.index(current_id) - 1) % len(THEME_ORDER)]
        elif args.restore:
            target_id = current_id
        elif args.theme_id:
            target_id = args.theme_id
        elif args.init:
            target_id = THEME_ORDER[0]
        else:
            print(current_id)
            return 0

        if target_id not in THEME_ORDER:
            print(
                f"Error: unknown theme '{target_id}'. Available: {', '.join(THEME_ORDER)}",
                file=sys.stderr,
            )
            return 2

        if args.dry_run:
            palettes = load_all_palettes()
            target_pal = palettes[target_id]
            target_wall = resolve_wallpaper(
                target_pal, state, keep_current=args.no_wallpaper
            )
            rendered = render_all_templates(target_pal, target_wall)
            # Also validate template rendering across all other palettes
            for tid, pal in palettes.items():
                if tid != target_id:
                    render_all_templates(
                        pal, resolve_wallpaper(pal, state, keep_current=False)
                    )
                render_spicetify_color_ini(pal)
                for fg_k, bg_k in (
                    ("text_primary", "bg_base"),
                    ("text_primary", "accent_muted"),
                    ("accent_bright", "bg_overlay"),
                    ("on_accent", "accent_primary"),
                ):
                    cr = contrast_ratio(pal[fg_k], pal[bg_k])
                    if cr < 4.5:
                        raise ValueError(
                            f"{tid}: Spicetify contrast failure {fg_k}/{bg_k}: {cr:.2f} < 4.5"
                        )
            print(
                f"DRY-RUN OK: validated {len(palettes)} palettes, "
                f"{len(rendered)} rendered outputs for '{target_id}' "
                f"(wallpaper={target_wall})"
            )
            return 0

        palette = load_palette(target_id)
        wallpaper_path = resolve_wallpaper(
            palette, state, keep_current=args.no_wallpaper
        )
        rendered = render_all_templates(palette, wallpaper_path)

        stage_and_commit_current(rendered)
        update_wall = not args.no_wallpaper
        apply_stage1_files(palette, rendered, wallpaper_path, update_wall=update_wall)

        state["active_theme"] = target_id
        if update_wall:
            state.setdefault("wallpapers", {})[target_id] = str(wallpaper_path)
        save_state(state)

        if not args.init:
            run_stage1_sweep(palette, wallpaper_path, update_wall=update_wall)
            sync_mode = bool(args.sync_sddm) or (
                bool(args.restore) and not os.environ.get("WAYLAND_DISPLAY")
            )
            if sync_mode:
                if not args.restore:
                    _reload_waybar_and_swayosd()
                apply_stage2_files(palette, rendered)
                _sync_toolkit_and_desktop_hooks(palette)
                sync_spicetify(
                    palette,
                    apply=True,
                    no_restart=args.restore,
                    force=args.with_spotify or args.force_spotify,
                )
                sync_sddm(
                    palette,
                    rendered["sddm-theme.conf"],
                    wallpaper_path,
                    explicit=args.sync_sddm,
                )
            else:
                spawn_bg_worker(
                    target_id,
                    wallpaper_path,
                    only_sddm=False,
                    is_restore=args.restore,
                    force_spotify=(args.with_spotify or args.force_spotify),
                )
            if args.notify:
                send_theme_notification(palette, wallpaper_path)
        else:
            apply_stage2_files(palette, rendered)
            sync_spicetify(palette, apply=False)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
