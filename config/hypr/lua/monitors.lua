-- Display layout for Acer Aspire A315-56 (eDP-1 1366x768@60) + fallback external monitor

hl.monitor({ output = "eDP-1", mode = "1366x768@60", position = "0x0", scale = 1 })
hl.monitor({ output = "",      mode = "preferred",   position = "auto", scale = 1 })
