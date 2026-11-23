-- Dynamic Hyprland Color Tokens (loaded from ~/.config/hypr/themes/current/hypr-colors.lua)

local current_path = (os.getenv("HOME") or "~") .. "/.config/hypr/themes/current/hypr-colors.lua"
local ok, loaded = pcall(dofile, current_path)
if ok and type(loaded) == "table" then
    return loaded
end

-- Safe fallback (Noir Obsidian & Blood Crimson)
return {
    bg_base             = "rgba(090708ff)",
    bg_surface          = "rgba(110C0Eff)",
    bg_elevated         = "rgba(1A1215ff)",
    bg_overlay          = "rgba(24181Cff)",
    bg_selection        = "rgba(2F2025ff)",

    border_active_start = "rgba(C81018ff)",
    border_active_end   = "rgba(6B0F16ff)",
    border_inactive     = "rgba(3D0A0Eff)",
    border_subtle       = "rgba(2F2025ff)",
    shadow_color        = "rgba(090708ff)",

    accent_primary      = "rgba(C81018ff)",
    accent_secondary    = "rgba(3D0A0Eff)",
    accent_bright       = "rgba(F24455ff)",
    accent_muted        = "rgba(6B0F16ff)",
    accent_hover        = "rgba(D91E2Aff)",
    on_accent           = "rgba(EAE0E0ff)",

    text_primary        = "rgba(EAE0E0ff)",
    text_secondary      = "rgba(A69295ff)",
    text_muted          = "rgba(6E5B5Eff)",

    void         = "rgba(090708ff)",
    surface0     = "rgba(110C0Eff)",
    surface1     = "rgba(1A1215ff)",
    surface2     = "rgba(24181Cff)",
    surface3     = "rgba(2F2025ff)",
    oxblood      = "rgba(3D0A0Eff)",
    burgundy     = "rgba(6B0F16ff)",
    velvet       = "rgba(9E1420ff)",
    crimson      = "rgba(C81018ff)",
    crimson_hi   = "rgba(D91E2Aff)",
    spark        = "rgba(F24455ff)",
    fg_primary   = "rgba(EAE0E0ff)",
    fg_secondary = "rgba(A69295ff)",
    fg_muted     = "rgba(6E5B5Eff)",
}
