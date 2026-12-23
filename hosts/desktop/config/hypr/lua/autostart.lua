-- Hyprland Session Autostart (CachyOS Gaming Desktop)

local scripts = (os.getenv("HOME") or "~") .. "/.config/hypr/scripts"

hl.on("hyprland.start", function()
    hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE XDG_MENU_PREFIX QT_QPA_PLATFORM QT_QPA_PLATFORMTHEME QT_STYLE_OVERRIDE XCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_THEME HYPRCURSOR_SIZE LIBVA_DRIVER_NAME __GLX_VENDOR_LIBRARY_NAME NVD_BACKEND ELECTRON_OZONE_PLATFORM_HINT")
    hl.exec_cmd("systemctl --user import-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE XDG_MENU_PREFIX QT_QPA_PLATFORM QT_QPA_PLATFORMTHEME QT_STYLE_OVERRIDE XCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_THEME HYPRCURSOR_SIZE LIBVA_DRIVER_NAME __GLX_VENDOR_LIBRARY_NAME NVD_BACKEND ELECTRON_OZONE_PLATFORM_HINT")
    hl.exec_cmd("sh -c 'ls \"$HOME\"/.cache/ksycoca6_* >/dev/null 2>&1 || XDG_MENU_PREFIX=plasma- kbuildsycoca6'")
    hl.exec_cmd("sh -c 'systemctl --user start hyprpolkitagent 2>/dev/null || /usr/lib/polkit-kde-authentication-agent-1 &'")

    hl.exec_cmd("sh -c 'if command -v awww-daemon >/dev/null 2>&1; then pgrep -x awww-daemon >/dev/null || exec awww-daemon; elif command -v swww-daemon >/dev/null 2>&1; then pgrep -x swww-daemon >/dev/null || exec swww-daemon; else pgrep -x hyprpaper >/dev/null || exec hyprpaper; fi'")
    hl.exec_cmd("waybar")
    hl.exec_cmd("mako")
    hl.exec_cmd("env GSK_RENDERER=cairo GDK_DISABLE=vulkan,gl swayosd-server")
    hl.exec_cmd("hypridle")

    hl.exec_cmd("wl-paste --type text --watch cliphist store")
    hl.exec_cmd("wl-paste --type image --watch cliphist store")

    hl.exec_cmd("hyprctl setcursor macOS 24")
    hl.exec_cmd("sh -c 'sleep 1.5 && exec " .. scripts .. "/theme-switcher.sh --restore'")
    hl.exec_cmd("sh -c 'sleep 1 && systemctl is-active -q input-remapper.service && command -v input-remapper-control >/dev/null 2>&1 && input-remapper-control --command stop-all && input-remapper-control --command autoload'")
    hl.exec_cmd(scripts .. "/power-key-inhibit.sh")
end)
