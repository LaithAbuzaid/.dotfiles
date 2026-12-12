#!/usr/bin/env bash
set -euo pipefail

THEME="$HOME/.config/rofi/cheatsheet.rasi"

# Toggle off if already open
if pkill -f 'rofi.*cheatsheet\.rasi' 2>/dev/null; then
    exit 0
fi

# Wait briefly if another Rofi (e.g., drun launcher) is closing and releasing its grab
for _ in $(seq 1 20); do
    pgrep -x rofi >/dev/null || break
    sleep 0.05
done

python3 - <<'PY' | rofi -dmenu -i -markup-rows -no-custom \
    -p "󰌌 Keybinds" \
    -mesg "Super + /  ·  Super + F1  ·  Type to filter  ·  Esc to close" \
    -theme "$THEME" >/dev/null || true
import html
import os
import re

lua_dir = os.path.expanduser("~/.config/hypr/lua")
keybinds_path = os.path.join(lua_dir, "keybinds.lua")
input_path = os.path.join(lua_dir, "input.lua")

with open(keybinds_path, encoding="utf-8") as f:
    lua_src = f.read()

# Strip Lua line comments (-- ...) outside quoted strings
clean_lines = []
for line in lua_src.splitlines():
    in_sq = in_dq = escaped = False
    cut = len(line)
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and (in_sq or in_dq):
            escaped = True
            continue
        if ch == "'" and not in_dq:
            in_sq = not in_sq
        elif ch == '"' and not in_sq:
            in_dq = not in_dq
        elif ch == "-" and not in_sq and not in_dq and idx + 1 < len(line) and line[idx + 1] == "-":
            cut = idx
            break
    clean_lines.append(line[:cut])
clean_src = "\n".join(clean_lines)

variables = {"scripts": os.path.expanduser("~/.config/hypr/scripts")}
for m_var in re.finditer(r'^\s*local\s+(\w+)\s*=\s*"([^"]*)"', clean_src, re.M):
    variables[m_var.group(1)] = m_var.group(2)

def eval_lua_str(expr, loop_vars=None):
    loop_vars = loop_vars or {}
    parts = []
    for tok in re.split(r"\s*\.\.\s*", expr.strip()):
        tok = tok.strip()
        if (tok.startswith('"') and tok.endswith('"')) or (tok.startswith("'") and tok.endswith("'")):
            parts.append(tok[1:-1])
        elif tok in loop_vars:
            parts.append(str(loop_vars[tok]))
        elif tok in variables:
            parts.append(variables[tok])
        else:
            parts.append(tok)
    return "".join(parts)

def split_top_args(arg_str):
    args = []
    cur = []
    depth_p = depth_b = 0
    in_sq = in_dq = escaped = False
    for ch in arg_str:
        if escaped:
            cur.append(ch)
            escaped = False
            continue
        if ch == "\\" and (in_sq or in_dq):
            cur.append(ch)
            escaped = True
            continue
        if ch == "'" and not in_dq:
            in_sq = not in_sq
        elif ch == '"' and not in_sq:
            in_dq = not in_dq
        elif not in_sq and not in_dq:
            if ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p -= 1
            elif ch == "{":
                depth_b += 1
            elif ch == "}":
                depth_b -= 1
            elif ch == "," and depth_p == 0 and depth_b == 0:
                args.append("".join(cur).strip())
                cur = []
                continue
        cur.append(ch)
    if cur:
        args.append("".join(cur).strip())
    return args

def mask_define_submap_blocks(src_text):
    buf = list(src_text)
    pos = 0
    for m in re.finditer(r"\bhl\.define_submap\s*\(", src_text):
        if m.start() < pos:
            continue
        i = m.end()
        depth = 1
        in_sq = in_dq = escaped = False
        while i < len(src_text) and depth > 0:
            ch = src_text[i]
            if escaped:
                escaped = False
            elif ch == "\\" and (in_sq or in_dq):
                escaped = True
            elif ch == "'" and not in_dq:
                in_sq = not in_sq
            elif ch == '"' and not in_sq:
                in_dq = not in_dq
            elif not in_sq and not in_dq:
                if ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
            i += 1
        for k in range(m.start(), i):
            if buf[k] != "\n":
                buf[k] = " "
        pos = i
    return "".join(buf)

def extract_bind_calls(src_block):
    calls = []
    pos = 0
    for m in re.finditer(r"\bhl\.bind\s*\(", src_block):
        if m.start() < pos:
            continue
        i = m.end()
        depth = 1
        in_sq = in_dq = escaped = False
        while i < len(src_block) and depth > 0:
            ch = src_block[i]
            if escaped:
                escaped = False
            elif ch == "\\" and (in_sq or in_dq):
                escaped = True
            elif ch == "'" and not in_dq:
                in_sq = not in_sq
            elif ch == '"' and not in_sq:
                in_dq = not in_dq
            elif not in_sq and not in_dq:
                if ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
            i += 1
        calls.append(src_block[m.end():i - 1])
        pos = i
    return calls

def parse_key_combo(combo_str):
    tokens = [t.strip() for t in combo_str.split("+") if t.strip()]
    if len(tokens) == 1:
        return "", tokens[0]
    return " ".join(tokens[:-1]), tokens[-1]

def parse_dispatcher(dsp_expr, loop_vars=None):
    dsp_expr = dsp_expr.strip()
    m_exec = re.match(r"^hl\.dsp\.exec_cmd\s*\((.*)\)$", dsp_expr, re.S)
    if m_exec:
        return "exec", eval_lua_str(m_exec.group(1), loop_vars)
    if re.match(r"^hl\.dsp\.window\.close\s*\(", dsp_expr):
        return "killactive", ""
    m_fs = re.match(r"^hl\.dsp\.window\.fullscreen\s*\(\s*\{(.*)\}\s*\)$", dsp_expr, re.S)
    if m_fs:
        mode = re.search(r'mode\s*=\s*"([^"]+)"', m_fs.group(1))
        return "fullscreen", "1" if (mode and mode.group(1) == "maximized") else "0"
    if re.match(r"^hl\.dsp\.window\.float\s*\(", dsp_expr):
        return "togglefloating", ""
    m_lay = re.match(r'^hl\.dsp\.layout\s*\(\s*"([^"]+)"\s*\)$', dsp_expr)
    if m_lay:
        return "layoutmsg", m_lay.group(1)
    m_focus = re.match(r"^hl\.dsp\.focus\s*\(\s*\{(.*)\}\s*\)$", dsp_expr, re.S)
    if m_focus:
        body = m_focus.group(1)
        m_dir = re.search(r'direction\s*=\s*"([^"]+)"', body)
        if m_dir:
            return "movefocus", m_dir.group(1)
        m_ws = re.search(r"workspace\s*=\s*(.+?)(?:,|$)", body)
        if m_ws:
            return "workspace", eval_lua_str(m_ws.group(1), loop_vars)
    m_wmove = re.match(r"^hl\.dsp\.window\.move\s*\(\s*\{(.*)\}\s*\)$", dsp_expr, re.S)
    if m_wmove:
        body = m_wmove.group(1)
        m_dir = re.search(r'direction\s*=\s*"([^"]+)"', body)
        if m_dir:
            return "movewindow", m_dir.group(1)
        m_ws = re.search(r"workspace\s*=\s*(.+?)(?:,|$)", body)
        if m_ws:
            return "movetoworkspace", eval_lua_str(m_ws.group(1), loop_vars)
    m_wres = re.match(r"^hl\.dsp\.window\.resize\s*\((.*)\)$", dsp_expr, re.S)
    if m_wres:
        inner = m_wres.group(1).strip()
        return ("resizeactive", inner) if inner else ("resizewindow", "")
    if re.match(r"^hl\.dsp\.window\.drag\s*\(", dsp_expr):
        return "movewindow", ""
    m_spec = re.match(r'^hl\.dsp\.workspace\.toggle_special\s*\(\s*"([^"]+)"\s*\)$', dsp_expr)
    if m_spec:
        return "togglespecialworkspace", m_spec.group(1)
    return "lua", dsp_expr

raw_binds = []
submap_masked_src = mask_define_submap_blocks(clean_src)
loop_ranges = []
for m_for in re.finditer(r"for\s+(\w+)\s*=\s*(\d+)\s*,\s*(\d+)\s+do(.*?)\bend\b", submap_masked_src, re.S):
    loop_ranges.append((m_for.start(), m_for.end()))
    var_name, start_i, end_i, block = m_for.group(1), int(m_for.group(2)), int(m_for.group(3)), m_for.group(4)
    for val in range(start_i, end_i + 1):
        lv = {var_name: val}
        for call_body in extract_bind_calls(block):
            args = split_top_args(call_body)
            if len(args) >= 2:
                mods, key = parse_key_combo(eval_lua_str(args[0], lv))
                disp, arg = parse_dispatcher(args[1], lv)
                raw_binds.append((m_for.start() + val, mods, key, disp, arg))

# Collect non-loop top-level hl.bind calls in file order
masked = list(submap_masked_src)
for s, e in loop_ranges:
    for idx in range(s, e):
        masked[idx] = " "
masked_src = "".join(masked)
for m_pos, call_body in zip(
    [m.start() for m in re.finditer(r"\bhl\.bind\s*\(", masked_src)],
    extract_bind_calls(masked_src),
):
    args = split_top_args(call_body)
    if len(args) >= 2:
        mods, key = parse_key_combo(eval_lua_str(args[0]))
        disp, arg = parse_dispatcher(args[1])
        raw_binds.append((m_pos, mods, key, disp, arg))

raw_binds.sort(key=lambda x: x[0])
raw_binds = [(mods, key, disp, arg) for _, mods, key, disp, arg in raw_binds]

KEY_NAMES = {
    "code:61": "/",
    "Slash": "/",
    "slash": "/",
    "code:67": "F1",
    "Return": "Enter",
    "Grave": "`",
    "Escape": "Esc",
    "mouse:272": "LMB",
    "mouse:273": "RMB",
    "mouse_down": "Wheel Down",
    "mouse_up": "Wheel Up",
    "XF86PowerOff": "Power Button",
}

def fmt_combo(mods, key):
    mod_tokens = [m.strip().upper() for m in mods.split() if m.strip()]
    mod_map = {"SUPER": "Super", "SHIFT": "Shift", "CTRL": "Ctrl", "ALT": "Alt"}
    pretty_mods = [mod_map.get(m, m.title()) for m in mod_tokens]
    pretty_key = KEY_NAMES.get(key, key)
    return " + ".join(pretty_mods + [pretty_key]) if pretty_mods else pretty_key

def describe_action(disp, arg):
    base_arg = os.path.basename(arg.split()[0]) if arg else ""
    if disp == "exec":
        if "keybinds-cheatsheet.sh" in arg:
            return ("System", "Keybind Cheat Sheet (This Overlay)")
        if arg == "kitty":
            return ("Apps", "Launch Terminal (Kitty)")
        if "theme-picker-rofi.sh" in arg:
            return ("Apps", "Theme Switcher (Curated Palettes)")
        if "rofi" in arg:
            return ("Apps", "App Launcher (Rofi)")
        if arg == "firefox":
            return ("Apps", "Browser (Firefox)")
        if "dolphin" in arg:
            return ("Apps", "File Manager (Dolphin)")
        if "wallpaper-picker.sh" in arg:
            return ("Apps", "Visual Wallpaper Switcher")
        if "clipboard.sh" in arg:
            return ("Apps", "Clipboard History (Cliphist)")
        if "hyprpicker" in arg:
            return ("Apps", "Color Picker (Hyprpicker)")
        if "power-menu.sh" in arg:
            return ("System", "Power / Logout Menu")
        if arg == "hyprlock":
            return ("System", "Lock Screen (Hyprlock)")
        if "dnd-toggle.sh" in arg:
            return ("System", "Toggle Do Not Disturb (Mako)")
        if "gamemode.sh" in arg or "hypr-daemon gamemode" in arg:
            return ("System", "Toggle Game Mode (Zero Visual Overhead)")
        if "show-desktop" in arg:
            return ("Workspaces", "Show Desktop (Empty Workspace 1-5)")
        if "screenshot.sh region" in arg:
            return ("Capture/Media", "Region Screenshot (Clip + File)")
        if "screenshot.sh full" in arg:
            return ("Capture/Media", "Full Screenshot (Clip + File)")
        if "screenshot.sh annotate" in arg:
            return ("Capture/Media", "Region Annotate (Swappy)")
        if "swayosd-client --output-volume" in arg:
            return ("Capture/Media", "Volume / Output Mute (SwayOSD)")
        if "swayosd-client --input-volume" in arg:
            return ("Capture/Media", "Mic Mute Toggle (SwayOSD)")
        if "swayosd-client --brightness" in arg:
            return ("Capture/Media", "Backlight Up / Down (SwayOSD)")
        if "playerctl" in arg or "hypr-panel-ctl" in arg:
            return ("Capture/Media", "Media Play / Pause / Next / Prev / Volume")
        return ("System", f"Run {base_arg or arg}")
    if disp == "killactive":
        return ("Windows", "Close Active Window")
    if disp == "fullscreen":
        return ("Windows", "Monocle Maximize (Keep Bar)" if arg == "1" else "Fullscreen Toggle")
    if disp == "togglefloating":
        return ("Windows", "Toggle Floating")
    if disp == "layoutmsg" and arg == "togglesplit":
        return ("Windows", "Toggle Split Direction")
    if disp == "movefocus":
        return ("Windows", "Move Focus (Vim HJKL / Arrows)")
    if disp == "movewindow":
        return ("Windows", "Move Window (Drag or Shift+HJKL/Arrows)")
    if disp == "resizeactive":
        return ("Windows", "Resize Window (Ctrl+HJKL/Arrows)")
    if disp == "resizewindow":
        return ("Windows", "Drag Resize Window")
    if disp == "workspace":
        if arg in {"e+1", "e-1"}:
            return ("Workspaces", "Cycle Workspaces")
        if arg.isdigit():
            return ("Workspaces", "Switch Workspace 1-9")
        return ("Workspaces", f"Workspace {arg}")
    if disp == "movetoworkspace":
        if arg == "special:scratchpad":
            return ("Workspaces", "Send Window to Scratchpad")
        if arg.isdigit():
            return ("Workspaces", "Move Window to Workspace 1-9")
        return ("Workspaces", f"Move to {arg}")
    if disp == "togglespecialworkspace" and arg == "scratchpad":
        return ("Workspaces", "Toggle Scratchpad")
    return ("System", f"{disp} {arg}".strip())

entries = []
seen = set()

def add_row(cat, shortcut, desc):
    key_id = (cat, shortcut, desc)
    if key_id not in seen:
        seen.add(key_id)
        entries.append((cat, shortcut, desc))

handled = set()
combos_by_desc = {}
for idx, (mods, key, disp, arg) in enumerate(raw_binds):
    cat, desc = describe_action(disp, arg)
    combos_by_desc.setdefault((cat, desc), []).append((idx, mods, key, disp, arg))

for idx, (mods, key, disp, arg) in enumerate(raw_binds):
    if idx in handled:
        continue
    cat, desc = describe_action(disp, arg)
    group = combos_by_desc[(cat, desc)]

    if desc == "App Launcher (Rofi)":
        for j, *_ in group: handled.add(j)
        add_row(cat, " / ".join(fmt_combo(m, k) for _, m, k, *_ in group), desc)
    elif desc == "Keybind Cheat Sheet (This Overlay)":
        for j, *_ in group: handled.add(j)
        add_row(cat, " / ".join(fmt_combo(m, k) for _, m, k, *_ in group), desc)
    elif desc == "Lock Screen (Hyprlock)":
        for j, *_ in group: handled.add(j)
        add_row(cat, " / ".join(fmt_combo(m, k) for _, m, k, *_ in group), desc)
    elif desc == "Power / Logout Menu":
        for j, *_ in group: handled.add(j)
        add_row(cat, " / ".join(fmt_combo(m, k) for _, m, k, *_ in group), desc)
    elif desc == "Move Focus (Vim HJKL / Arrows)":
        for j, *_ in group: handled.add(j)
        add_row("Windows", "Super + H/J/K/L / Arrows", "Move Window Focus")
    elif desc == "Move Window (Drag or Shift+HJKL/Arrows)":
        for j, *_ in group: handled.add(j)
        add_row("Windows", "Super + Shift + H/J/K/L", "Move Window (or Arrow Keys)")
        add_row("Windows", "Super + LMB / RMB", "Drag Move / Drag Resize")
    elif desc == "Drag Resize Window":
        for j, *_ in group: handled.add(j)
    elif desc == "Resize Window (Ctrl+HJKL/Arrows)":
        for j, *_ in group: handled.add(j)
        add_row("Windows", "Super + Ctrl + H/J/K/L", "Resize Window (or Arrow Keys)")
    elif desc == "Switch Workspace 1-9":
        for j, *_ in group: handled.add(j)
        add_row("Workspaces", "Super + 1..9, 0", "Switch Workspace 1-10")
    elif desc == "Move Window to Workspace 1-9":
        for j, *_ in group: handled.add(j)
        add_row("Workspaces", "Super + Shift + 1..9, 0", "Move Window to Workspace 1-10")
    elif desc == "Cycle Workspaces":
        for j, *_ in group: handled.add(j)
        add_row("Workspaces", "Super + Tab / Wheel", "Next / Prev Workspace (+Shift)")
    elif desc == "Region Screenshot (Clip + File)":
        for j, *_ in group: handled.add(j)
        add_row("Capture/Media", "Print / Super + Shift + S", desc)
    elif desc in {"Volume / Output Mute (SwayOSD)", "Mic Mute Toggle (SwayOSD)"}:
        for (c2, d2), grp2 in combos_by_desc.items():
            if d2 in {"Volume / Output Mute (SwayOSD)", "Mic Mute Toggle (SwayOSD)"}:
                for j, *_ in grp2: handled.add(j)
        add_row("Capture/Media", "XF86 Audio Keys", "Volume Up / Down / Mute / Mic")
    elif desc == "Backlight Up / Down (SwayOSD)":
        for j, *_ in group: handled.add(j)
        add_row("Capture/Media", "XF86 Brightness Keys", "Backlight Up / Down (SwayOSD)")
    elif desc == "Media Play / Pause / Next / Prev":
        for j, *_ in group: handled.add(j)
        add_row("Capture/Media", "XF86 Media Keys", desc)
    else:
        handled.add(idx)
        add_row(cat, fmt_combo(mods, key), desc)

if re.search(r'hl\.define_submap\s*\(\s*"empty"', clean_src):
    add_row("Apps", "Type (Empty Workspace)", "Search & Launch Apps in Rofi")

if os.path.exists(input_path):
    with open(input_path, encoding="utf-8") as f:
        inp = f.read()
    if re.search(r"fingers\s*=\s*3", inp) and re.search(r'direction\s*=\s*"horizontal"', inp) and re.search(r'action\s*=\s*"workspace"', inp):
        add_row("Workspaces", "3-Finger Swipe L/R", "Swipe Between Workspaces")
    if "grp:alt_shift_toggle" in inp:
        add_row("System", "Alt + Shift", "Switch Keyboard Layout (US / AR)")

ORDER = ["Apps", "Windows", "Workspaces", "Capture/Media", "System"]
entries.sort(key=lambda item: ORDER.index(item[0]) if item[0] in ORDER else 99)

accent_col = "#D91E2A"
key_col_hex = "#EAE0E0"
desc_col_hex = "#A69295"
pal_json = os.path.expanduser("~/.config/hypr/themes/current/palette.json")
if os.path.isfile(pal_json):
    try:
        import json
        with open(pal_json, encoding="utf-8") as pf:
            pal = json.load(pf)
        accent_col = pal.get("accent_hover", accent_col)
        key_col_hex = pal.get("text_primary", key_col_hex)
        desc_col_hex = pal.get("text_secondary", desc_col_hex)
    except Exception:
        pass

for cat, shortcut, desc in entries:
    cat_tag = html.escape(f"[{cat}]".ljust(16))
    key_col = html.escape(shortcut.ljust(28))
    desc_col = html.escape(desc)
    print(
        f"<span foreground='{accent_col}' weight='bold'>{cat_tag}</span> "
        f"<span foreground='{key_col_hex}' weight='bold'>{key_col}</span> "
        f"<span foreground='{desc_col_hex}'>{desc_col}</span>"
    )
PY
