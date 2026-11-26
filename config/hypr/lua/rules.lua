-- Hyprland 0.56.2 Window & Layer Rules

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
