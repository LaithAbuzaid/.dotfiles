-- Curated Multi-Theme Visuals + Competitive Gaming Latency Tuning

local c = require("lua.colors")

hl.config({
    general = {
        gaps_in = 4,
        gaps_out = 6,
        border_size = 2,
        col = {
            active_border = { colors = { c.border_active_start, c.border_active_end }, angle = 45 },
            inactive_border = c.border_inactive,
        },
        layout = "dwindle",
        resize_on_border = true,
        allow_tearing = true,
    },

    decoration = {
        rounding = 6,
        active_opacity = 1.0,
        inactive_opacity = 0.96,

        blur = {
            enabled = false,
        },

        shadow = {
            enabled = false,
            color = c.shadow_color,
        },
    },

    group = {
        col = {
            border_active = c.border_active_start,
            border_inactive = c.border_inactive,
        },
    },

    animations = {
        enabled = true,
    },

    dwindle = {
        preserve_split = true,
        smart_split = false,
    },

    misc = {
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        force_default_wallpaper = 0,
        mouse_move_enables_dpms = true,
        key_press_enables_dpms = true,
        enable_anr_dialog = false,
        vrr = 2,
    },

    debug = {
        vfr = true,
    },

    render = {
        direct_scanout = 2,
    },

    cursor = {
        no_break_fs_vrr = 2,
    },

    opengl = {
        nvidia_anti_flicker = false,
    },
})

hl.curve("crisp",  { type = "bezier", points = { { 0.16, 1 }, { 0.3, 1 } } })
hl.curve("quick",  { type = "bezier", points = { { 0.25, 1 }, { 0.5, 1 } } })
hl.curve("snappy", { type = "bezier", points = { { 0.22, 1 }, { 0.36, 1 } } })

hl.animation({ leaf = "global",        enabled = true, speed = 2.5, bezier = "crisp" })
hl.animation({ leaf = "windows",       enabled = true, speed = 2.5, bezier = "crisp",  style = "popin 90%" })
hl.animation({ leaf = "windowsOut",    enabled = true, speed = 2.0, bezier = "quick",  style = "popin 90%" })
hl.animation({ leaf = "border",        enabled = true, speed = 2.5, bezier = "quick" })
hl.animation({ leaf = "fade",          enabled = true, speed = 2.0, bezier = "quick" })
hl.animation({ leaf = "layers",        enabled = true, speed = 1.8, bezier = "snappy", style = "popin 95%" })
hl.animation({ leaf = "layersIn",      enabled = true, speed = 1.8, bezier = "snappy", style = "popin 95%" })
hl.animation({ leaf = "layersOut",     enabled = true, speed = 1.5, bezier = "snappy", style = "fade" })
hl.animation({ leaf = "fadeLayersIn",  enabled = true, speed = 1.8, bezier = "snappy" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.5, bezier = "snappy" })
hl.animation({ leaf = "workspaces",    enabled = true, speed = 2.5, bezier = "crisp",  style = "slide" })
