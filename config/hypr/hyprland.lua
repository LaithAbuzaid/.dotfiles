-- Noir Obsidian & Blood Crimson — Main Hyprland Lua Entrypoint (Hyprland 0.56.2+)

hl.config({
    ecosystem = {
        no_update_news = true,
    },
})

require("lua.monitors")
require("lua.env")
require("lua.input")
require("lua.appearance")
require("lua.rules")
require("lua.autostart")
require("lua.keybinds")
