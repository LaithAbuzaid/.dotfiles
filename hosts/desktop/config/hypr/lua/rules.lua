-- Hyprland 0.57.2 Window & Layer Rules (Desktop + Competitive Gaming)

-- Floating utility & system dialogs
hl.window_rule({
    name  = "pavucontrol",
    match = { class = "^(pavucontrol|org\\.pulseaudio\\.pavucontrol)$" },
    float = true,
    center = true,
    size = "720 460",
})

hl.window_rule({
    name  = "blueman-manager",
    match = { class = "^(blueman-manager)$" },
    float = true,
    center = true,
    size = "660 440",
})

hl.window_rule({
    name  = "nm-connection-editor",
    match = { class = "^(nm-connection-editor)$" },
    float = true,
    center = true,
    size = "620 440",
})

hl.window_rule({
    name  = "kcalc",
    match = { class = "^(org\\.kde\\.kcalc)$" },
    float = true,
    center = true,
    size = "420 480",
})

hl.window_rule({
    name  = "swappy",
    match = { class = "^(swappy)$" },
    float = true,
    center = true,
})

hl.window_rule({
    name  = "hyprpolkitagent",
    match = { class = "^(hyprpolkitagent)$" },
    float = true,
    center = true,
})

hl.window_rule({
    name  = "xdg-desktop-portal-gtk",
    match = { class = "^(xdg-desktop-portal-gtk)$" },
    float = true,
    center = true,
    size = "860 540",
})

hl.window_rule({
    name  = "discord-updater",
    match = { class = "^(discord)$", title = "^(Discord Updater)$" },
    float = true,
    center = true,
    size = "320 360",
})

hl.window_rule({
    name         = "rmpc-fzf-picker",
    match        = { class = "^(rmpc-fzf-picker)$" },
    float        = true,
    center       = true,
    size         = "880 540",
    stay_focused = true,
    dim_around   = true,
    animation    = "popin 95%",
})

-- Steam Friends List, settings, and notification popups
hl.window_rule({
    name             = "steam-dialogs",
    match            = {
        class = "^(steam)$",
        title = "^(Friends List|Steam Settings|Special Offers|News|Update News|.*Notification.*)$",
    },
    float            = true,
    no_initial_focus = true,
})

hl.window_rule({
    name             = "steam-empty-popups",
    match            = {
        class = "^(steam)$",
        title = "^()$",
    },
    float            = true,
    no_initial_focus = true,
})

-- Fix dragging issues with empty XWayland popup windows
hl.window_rule({
    name  = "fix-xwayland-drags",
    match = {
        class      = "^$",
        title      = "^$",
        xwayland   = true,
        float      = true,
        fullscreen = false,
        pin        = false,
    },
    no_focus = true,
})

-- Competitive gaming: fullscreen, idle inhibit, zero compositor overhead, tearing allowed
hl.window_rule({
    name         = "gaming-fullscreen-low-latency",
    match        = {
        class = "^(steam_app_.*|gamescope|[Oo]su!.*|[Mm]inecraft.*|[Cc]emu|cs2|[Rr]ainbow[Ss]ix.*|[Ee]lden[Rr]ing.*|[Ss]ekiro.*|project8\\.exe|deadlock\\.exe)$",
    },
    fullscreen   = true,
    idle_inhibit = "fullscreen",
    content      = "game",
    no_blur      = true,
    no_shadow    = true,
    no_anim      = true,
    opaque       = true,
    immediate    = true,
})

-- Deadlock (AppID 1422450): keep 144Hz VRR (misc.vrr=2) while bypassing direct_scanout=2
-- (NVIDIA 620.x + Proton Wayland XB24 buffers fail KMS AddFB2 import and trigger a DP-1 modeset loop)
hl.window_rule({
    name      = "deadlock-vrr-override",
    match     = { class = "^(steam_app_1422450|project8\\.exe|deadlock\\.exe)$" },
    immediate = false,
    content   = "none",
})

-- File dialogs & Picture-in-Picture
hl.window_rule({
    name  = "file-dialogs",
    match = { title = "^(Open File|Save File|Save As|Select Folder|File Upload)$" },
    float = true,
    center = true,
})

hl.window_rule({
    name  = "picture-in-picture",
    match = { title = "^(Picture-in-Picture)$" },
    float = true,
    pin = true,
    keep_aspect_ratio = true,
    size = "420 236",
})

-- Suppress maximize requests from misbehaving apps
hl.window_rule({
    name  = "suppress-maximize-events",
    match = { class = ".*" },
    suppress_event = "maximize",
})

-- Borderless, gapless maximize mode (keeps Waybar visible at the top)
hl.workspace_rule({
    workspace   = "f[1]",
    border_size = 0,
    gaps_out    = 0,
})

-- Crisp, zero-blur layer pop-in for Rofi launcher & visual pickers
hl.layer_rule({
    name      = "rofi-popin",
    match     = { namespace = "^rofi$" },
    animation = "popin 95%",
    blur      = false,
})
