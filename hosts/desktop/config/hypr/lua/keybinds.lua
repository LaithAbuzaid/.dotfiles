-- Noir Obsidian & Blood Crimson — Ergonomic Keybinds (Super Primary)

local mod = "SUPER"
local scripts = (os.getenv("HOME") or "~") .. "/.config/hypr/scripts"

local function launch_rofi(filter_char)
    hl.dispatch(hl.dsp.submap("reset"))
    if filter_char then
        hl.exec_cmd("sh -c 'pgrep -x rofi >/dev/null || exec rofi -show drun -m -1 -filter " .. filter_char .. "'")
    else
        hl.exec_cmd("sh -c 'pkill -x rofi || exec rofi -show drun -m -1'")
    end
end

-- Core Apps & Overlays
hl.bind(mod .. " + Return",    hl.dsp.exec_cmd("kitty"),                                { submap_universal = true })
hl.bind(mod .. " + Space",     function() launch_rofi(nil) end,                         { submap_universal = true })
hl.bind(mod .. " + B",         hl.dsp.exec_cmd("firefox"),                               { submap_universal = true })
hl.bind(mod .. " + E",         hl.dsp.exec_cmd("XDG_MENU_PREFIX=plasma- dolphin"),       { submap_universal = true })
hl.bind(mod .. " + code:61",   hl.dsp.exec_cmd(scripts .. "/keybinds-cheatsheet.sh"),    { submap_universal = true })
hl.bind(mod .. " + code:67",   hl.dsp.exec_cmd(scripts .. "/keybinds-cheatsheet.sh"),    { submap_universal = true })
hl.bind(mod .. " + W",         function() hl.dispatch(hl.dsp.submap("reset")); hl.exec_cmd(scripts .. "/wallpaper-picker.sh") end,  { submap_universal = true })
hl.bind(mod .. " + SHIFT + T", function() hl.dispatch(hl.dsp.submap("reset")); hl.exec_cmd(scripts .. "/theme-picker-rofi.sh") end, { submap_universal = true })
hl.bind(mod .. " + V",         hl.dsp.exec_cmd(scripts .. "/clipboard.sh"),              { submap_universal = true })
hl.bind(mod .. " + X",         hl.dsp.exec_cmd(scripts .. "/power-menu.sh"),             { submap_universal = true })
hl.bind("XF86PowerOff",        hl.dsp.exec_cmd(scripts .. "/power-menu.sh"),             { submap_universal = true })
hl.bind(mod .. " + Escape",    hl.dsp.exec_cmd("hyprlock"),                              { submap_universal = true })
hl.bind(mod .. " + ALT + L",   hl.dsp.exec_cmd("hyprlock"),                              { submap_universal = true })
hl.bind(mod .. " + SHIFT + N", hl.dsp.exec_cmd(scripts .. "/dnd-toggle.sh"),             { submap_universal = true })
hl.bind(mod .. " + SHIFT + C", hl.dsp.exec_cmd("hyprpicker -a"),                         { submap_universal = true })
hl.bind(mod .. " + SHIFT + G", hl.dsp.exec_cmd("hypr-daemon gamemode toggle"),    { submap_universal = true, description = "Toggle Game Mode (Zero Visual Overhead)" })

-- Window Management
hl.bind(mod .. " + Q",         hl.dsp.window.close(),                                                  { submap_universal = true })
hl.bind(mod .. " + F",         hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }),   { submap_universal = true })
hl.bind(mod .. " + SHIFT + F", hl.dsp.window.fullscreen({ mode = "maximized",  action = "toggle" }),   { submap_universal = true })
hl.bind(mod .. " + T",         hl.dsp.window.float({ action = "toggle" }),                             { submap_universal = true })
hl.bind(mod .. " + S",         hl.dsp.layout("togglesplit"),                                           { submap_universal = true })

-- Focus (Vim HJKL + Arrows)
hl.bind(mod .. " + H",     hl.dsp.focus({ direction = "left" }),  { submap_universal = true })
hl.bind(mod .. " + J",     hl.dsp.focus({ direction = "down" }),  { submap_universal = true })
hl.bind(mod .. " + K",     hl.dsp.focus({ direction = "up" }),    { submap_universal = true })
hl.bind(mod .. " + L",     hl.dsp.focus({ direction = "right" }), { submap_universal = true })
hl.bind(mod .. " + Left",  hl.dsp.focus({ direction = "left" }),  { submap_universal = true })
hl.bind(mod .. " + Down",  hl.dsp.focus({ direction = "down" }),  { submap_universal = true })
hl.bind(mod .. " + Up",    hl.dsp.focus({ direction = "up" }),    { submap_universal = true })
hl.bind(mod .. " + Right", hl.dsp.focus({ direction = "right" }), { submap_universal = true })

-- Move Windows (Super + Shift + HJKL / Arrows)
hl.bind(mod .. " + SHIFT + H",     hl.dsp.window.move({ direction = "left" }),  { submap_universal = true })
hl.bind(mod .. " + SHIFT + J",     hl.dsp.window.move({ direction = "down" }),  { submap_universal = true })
hl.bind(mod .. " + SHIFT + K",     hl.dsp.window.move({ direction = "up" }),    { submap_universal = true })
hl.bind(mod .. " + SHIFT + L",     hl.dsp.window.move({ direction = "right" }), { submap_universal = true })
hl.bind(mod .. " + SHIFT + Left",  hl.dsp.window.move({ direction = "left" }),  { submap_universal = true })
hl.bind(mod .. " + SHIFT + Down",  hl.dsp.window.move({ direction = "down" }),  { submap_universal = true })
hl.bind(mod .. " + SHIFT + Up",    hl.dsp.window.move({ direction = "up" }),    { submap_universal = true })
hl.bind(mod .. " + SHIFT + Right", hl.dsp.window.move({ direction = "right" }), { submap_universal = true })

-- Resize Windows (Super + Ctrl + HJKL / Arrows)
hl.bind(mod .. " + CTRL + H",     hl.dsp.window.resize({ x = -40, y = 0,   relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + J",     hl.dsp.window.resize({ x = 0,   y = 40,  relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + K",     hl.dsp.window.resize({ x = 0,   y = -40, relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + L",     hl.dsp.window.resize({ x = 40,  y = 0,   relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + Left",  hl.dsp.window.resize({ x = -40, y = 0,   relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + Down",  hl.dsp.window.resize({ x = 0,   y = 40,  relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + Up",    hl.dsp.window.resize({ x = 0,   y = -40, relative = true }), { repeating = true, submap_universal = true })
hl.bind(mod .. " + CTRL + Right", hl.dsp.window.resize({ x = 40,  y = 0,   relative = true }), { repeating = true, submap_universal = true })

-- Workspaces (1-10)
for i = 1, 9 do
    hl.bind(mod .. " + " .. i,             hl.dsp.focus({ workspace = i }),       { submap_universal = true })
    hl.bind(mod .. " + SHIFT + " .. i,     hl.dsp.window.move({ workspace = i }), { submap_universal = true })
end
hl.bind(mod .. " + 0",             hl.dsp.focus({ workspace = 10 }),       { submap_universal = true })
hl.bind(mod .. " + SHIFT + 0",     hl.dsp.window.move({ workspace = 10 }), { submap_universal = true })

hl.bind(mod .. " + Tab",         hl.dsp.focus({ workspace = "e+1" }), { submap_universal = true })
hl.bind(mod .. " + SHIFT + Tab", hl.dsp.focus({ workspace = "e-1" }), { submap_universal = true })
hl.bind(mod .. " + mouse_down",  hl.dsp.focus({ workspace = "e+1" }), { submap_universal = true })
hl.bind(mod .. " + mouse_up",    hl.dsp.focus({ workspace = "e-1" }), { submap_universal = true })
hl.bind(mod .. " + D",           hl.dsp.exec_cmd("hypr-daemon show-desktop"),    { submap_universal = true, description = "Show Desktop (Empty Workspace 1-5)" })

-- Scratchpad
hl.bind(mod .. " + Grave",         hl.dsp.workspace.toggle_special("scratchpad"),       { submap_universal = true })
hl.bind(mod .. " + SHIFT + Grave", hl.dsp.window.move({ workspace = "special:scratchpad" }), { submap_universal = true })

-- Mouse Move / Resize
hl.bind(mod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true, submap_universal = true })
hl.bind(mod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true, submap_universal = true })

-- Screenshots
hl.bind("Print",               hl.dsp.exec_cmd(scripts .. "/screenshot.sh region"),   { submap_universal = true })
hl.bind(mod .. " + SHIFT + S", hl.dsp.exec_cmd(scripts .. "/screenshot.sh region"),   { submap_universal = true })
hl.bind("SHIFT + Print",       hl.dsp.exec_cmd(scripts .. "/screenshot.sh full"),     { submap_universal = true })
hl.bind(mod .. " + CTRL + S",  hl.dsp.exec_cmd(scripts .. "/screenshot.sh annotate"), { submap_universal = true })

-- Hardware Media & Volume (SwayOSD + hypr-panel-ctl)
hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("swayosd-client --output-volume +2"),           { locked = true, repeating = true, submap_universal = true })
hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("swayosd-client --output-volume -2"),           { locked = true, repeating = true, submap_universal = true })
hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("swayosd-client --output-volume mute-toggle"),  { locked = true, submap_universal = true })
hl.bind("XF86AudioMicMute",      hl.dsp.exec_cmd("swayosd-client --input-volume mute-toggle"),   { locked = true, submap_universal = true })
hl.bind("XF86AudioPlay",         hl.dsp.exec_cmd("hypr-panel-ctl action play-pause"),            { locked = true, submap_universal = true })
hl.bind("XF86AudioPause",        hl.dsp.exec_cmd("hypr-panel-ctl action play-pause"),            { locked = true, submap_universal = true })
hl.bind("XF86AudioNext",         hl.dsp.exec_cmd("hypr-panel-ctl mpd next"),                     { locked = true, submap_universal = true, bypass = true, description = "MPD: Next Track" })
hl.bind("XF86AudioPrev",         hl.dsp.exec_cmd("hypr-panel-ctl action previous"),              { locked = true, submap_universal = true })

-- Active-Window App Volume (hypr-appvol, 2% steps)
hl.bind(mod .. " + ALT + mouse_down", hl.dsp.exec_cmd("hypr-appvol up"),   { submap_universal = true, description = "App Volume: Up (+2%)" })
hl.bind(mod .. " + ALT + mouse_up",   hl.dsp.exec_cmd("hypr-appvol down"), { submap_universal = true, description = "App Volume: Down (-2%)" })
hl.bind(mod .. " + ALT + Up",         hl.dsp.exec_cmd("hypr-appvol up"),   { repeating = true, submap_universal = true, description = "App Volume: Up (+2%)" })
hl.bind(mod .. " + ALT + Down",       hl.dsp.exec_cmd("hypr-appvol down"), { repeating = true, submap_universal = true, description = "App Volume: Down (-2%)" })
hl.bind(mod .. " + ALT + M",          hl.dsp.exec_cmd("hypr-appvol mute"), { submap_universal = true, description = "App Volume: Toggle Mute" })

-- Type-to-Search Rofi on Empty Workspaces (auto-managed by hypr-daemon)
hl.define_submap("empty", function()
    hl.bind("Escape", hl.dsp.submap("reset"))
    local letters = "abcdefghijklmnopqrstuvwxyz"
    for i = 1, #letters do
        local lo = letters:sub(i, i)
        local hi = lo:upper()
        hl.bind(lo, function()
            launch_rofi(lo)
        end)
        hl.bind("SHIFT + " .. lo, function()
            launch_rofi(hi)
        end)
    end
    for d = 0, 9 do
        local s = tostring(d)
        hl.bind(s, function()
            launch_rofi(s)
        end)
    end
end)

-- Discord Global Shortcuts
hl.bind("F7",  hl.dsp.global("discord:discord-toggle-mute"),              { submap_universal = true, bypass = true, description = "Discord: Toggle Mute" })
hl.bind("F8",  hl.dsp.global("discord:discord-toggle-deafen"),            { submap_universal = true, bypass = true, description = "Discord: Toggle Deafen" })
hl.bind("F12", hl.dsp.global("discord:discord-toggle-go-live-streaming"), { submap_universal = true, bypass = true, description = "Discord: Toggle Screen Share" })




-- AULA F75 Knob (MPD / rmpc Only: KEY_F14=code:192, KEY_F15=code:193, KEY_F16=code:194)
hl.bind("code:193", hl.dsp.exec_cmd("hypr-panel-ctl mpd vol +2"), { submap_universal = true, bypass = true, description = "MPD: Volume Up" })
hl.bind("code:192", hl.dsp.exec_cmd("hypr-panel-ctl mpd vol -2"), { submap_universal = true, bypass = true, description = "MPD: Volume Down" })
hl.bind("code:194", hl.dsp.exec_cmd("hypr-panel-ctl mpd toggle"), { submap_universal = true, bypass = true, description = "MPD: Play/Pause" })
