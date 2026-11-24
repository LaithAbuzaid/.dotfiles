-- Dual-monitor layout for CachyOS Gaming Desktop
-- Primary: Lenovo G25-10 (DP-1, 1920x1080@144Hz, VRR capable)
-- Secondary: Acer X203H (HDMI-A-1, 1366x768@60Hz, right of DP-1, bottom-aligned)

hl.monitor({ output = "DP-1",     mode = "1920x1080@144", position = "0x0",      scale = 1, vrr = 2 })
hl.monitor({ output = "HDMI-A-1", mode = "1366x768@60",   position = "1920x312", scale = 1, vrr = 0 })
hl.monitor({ output = "",         mode = "preferred",     position = "auto",     scale = 1 })

-- Workspaces 1-7 on primary 144Hz display
for i = 1, 7 do
    hl.workspace_rule({
        workspace = tostring(i),
        monitor   = "DP-1",
        default   = (i == 1),
    })
end

-- Workspaces 8-10 on secondary HDMI display
for i = 8, 10 do
    hl.workspace_rule({
        workspace = tostring(i),
        monitor   = "HDMI-A-1",
        default   = (i == 8),
    })
end
