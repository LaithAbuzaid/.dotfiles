use crate::hypr::HyprSockets;
use serde_json::Value;

const TRIGGER_EVENTS: &[&str] = &[
    "focusedmon",
    "focusedmonv2",
    "workspace",
    "workspacev2",
    "activewindow",
    "activewindowv2",
    "openwindow",
    "closewindow",
    "movewindow",
    "movewindowv2",
    "openlayer",
    "closelayer",
    "submap",
];

const PASSIVE_LAYERS: &[&str] = &[
    "hyprpaper",
    "awww-daemon",
    "swaybg",
    "waybar",
    "main-bar",
    "secondary-bar",
    "swayosd",
    "notifications",
    "mako",
    "selection",
];

const GLOBAL_BLOCKING_LAYERS: &[&str] = &[
    "rofi",
    "launcher",
    "hyprlock",
    "logout_dialog",
    "wlogout",
    "wofi",
    "fuzzel",
    "tofi",
];

pub fn is_trigger_event(event: &str) -> bool {
    TRIGGER_EVENTS.contains(&event)
}

#[derive(Debug, Default)]
pub struct SubmapSync {
    last_sent: Option<String>,
}

impl SubmapSync {
    pub fn sync(&mut self, socks: &HyprSockets) {
        let Ok(parts) = socks.batch_request(&[
            "j/monitors",
            "j/activeworkspace",
            "j/activewindow",
            "j/layers",
            "j/submap",
        ]) else {
            return;
        };
        if parts.len() < 5 {
            return;
        }

        let Some(target) =
            decide_target_submap(&parts[0], &parts[1], &parts[2], &parts[3], &parts[4])
        else {
            return;
        };

        if self.last_sent.as_deref() == Some(target) {
            let live = parse_submap(&parts[4]);
            let matches_live = (target == "empty" && live == "empty")
                || (target == "reset"
                    && (live.is_empty() || live == "default" || live == "reset"));
            if matches_live {
                return;
            }
        }

        let cmd = format!("dispatch hl.dsp.submap(\"{target}\")");
        if socks.request(&cmd).is_ok() {
            self.last_sent = Some(target.to_string());
        }
    }
}

fn parse_submap(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Ok(Value::String(s)) = serde_json::from_str::<Value>(trimmed) {
        return s;
    }
    trimmed.trim_matches('"').to_string()
}

pub fn decide_target_submap(
    monitors_json: &str,
    active_ws_json: &str,
    active_win_json: &str,
    layers_json: &str,
    submap_raw: &str,
) -> Option<&'static str> {
    let monitors: Value = serde_json::from_str(monitors_json).ok()?;
    let active_ws: Value = serde_json::from_str(active_ws_json).ok()?;
    let active_win: Value = serde_json::from_str(active_win_json).ok()?;
    let layers: Value = serde_json::from_str(layers_json).ok()?;

    let cur_submap = parse_submap(submap_raw);
    let in_empty = cur_submap == "empty";
    let in_default = cur_submap.is_empty() || cur_submap == "default" || cur_submap == "reset";

    if !in_empty && !in_default {
        return None;
    }

    let empty = workspace_is_truly_empty(&monitors, &active_ws, &active_win, &layers);
    if empty && !in_empty {
        Some("empty")
    } else if !empty && in_empty {
        Some("reset")
    } else {
        None
    }
}

fn workspace_is_truly_empty(
    monitors: &Value,
    active_ws: &Value,
    active_win: &Value,
    layers: &Value,
) -> bool {
    let Some(mon_arr) = monitors.as_array() else {
        return false;
    };
    let focused_mon = mon_arr
        .iter()
        .find(|m| m.get("focused").and_then(Value::as_bool) == Some(true))
        .or_else(|| mon_arr.first());
    let Some(mon) = focused_mon else {
        return false;
    };

    if let Some(sw) = mon.get("specialWorkspace").and_then(Value::as_object) {
        let sw_name = sw.get("name").and_then(Value::as_str).unwrap_or("").trim();
        let sw_addr = sw.get("address").and_then(Value::as_str).unwrap_or("").trim();
        let sw_id = sw.get("id").and_then(Value::as_i64).unwrap_or(0);
        if !sw_name.is_empty() || !sw_addr.is_empty() || sw_id != 0 {
            return false;
        }
    }

    let mon_name = mon.get("name").and_then(Value::as_str).unwrap_or("");
    let mon_ws_id = mon
        .get("activeWorkspace")
        .and_then(|w| w.get("id"))
        .and_then(Value::as_i64);
    let active_ws_id = active_ws.get("id").and_then(Value::as_i64);

    if mon_ws_id.is_none() || mon_ws_id != active_ws_id {
        return false;
    }

    if let Some(aw_mon) = active_ws.get("monitor").and_then(Value::as_str)
        && !aw_mon.is_empty()
        && !mon_name.is_empty()
        && aw_mon != mon_name
    {
        return false;
    }

    if active_ws
        .get("windows")
        .and_then(Value::as_u64)
        .unwrap_or(1)
        != 0
    {
        return false;
    }

    if let Some(addr) = active_win.get("address").and_then(Value::as_str)
        && !addr.is_empty()
        && addr != "0x0"
    {
        return false;
    }

    if let Some(layers_obj) = layers.as_object() {
        for (layer_mon, mon_val) in layers_obj {
            let Some(levels) = mon_val.get("levels").and_then(Value::as_object) else {
                continue;
            };
            for (lvl, entries) in levels {
                if lvl == "0" {
                    continue;
                }
                let Some(arr) = entries.as_array() else {
                    continue;
                };
                for item in arr {
                    let ns = item
                        .get("namespace")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .trim()
                        .to_ascii_lowercase();
                    if ns.is_empty() {
                        continue;
                    }
                    if GLOBAL_BLOCKING_LAYERS.contains(&ns.as_str()) || ns.starts_with("rofi") {
                        return false;
                    }
                    if layer_mon == mon_name && !PASSIVE_LAYERS.contains(&ns.as_str()) {
                        return false;
                    }
                }
            }
        }
    }

    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn switches_to_empty_and_back_with_live_layers() {
        let mons = r#"[{"name":"DP-1","focused":true,"activeWorkspace":{"id":2},"specialWorkspace":{"id":0,"name":""}}]"#;
        let mons_special = r#"[{"name":"DP-1","focused":true,"activeWorkspace":{"id":2},"specialWorkspace":{"id":-98,"name":"special:scratchpad"}}]"#;
        let ws_empty = r#"{"id":2,"windows":0,"monitor":"DP-1"}"#;
        let ws_busy = r#"{"id":2,"windows":1,"monitor":"DP-1"}"#;
        let win_none = r#"{}"#;
        let win_some = r#"{"address":"0x1234"}"#;
        let layers_bars = r#"{"DP-1":{"levels":{"0":[{"namespace":"awww-daemon"}],"2":[{"namespace":"main-bar"}]}},"HDMI-A-1":{"levels":{"0":[{"namespace":"awww-daemon"}],"2":[{"namespace":"secondary-bar"}]}}}"#;
        let layers_media = r#"{"DP-1":{"levels":{"2":[{"namespace":"main-bar"},{"namespace":"media-popover"}]}}}"#;
        let layers_rofi = r#"{"HDMI-A-1":{"levels":{"3":[{"namespace":"rofi-custom"}]}}}"#;

        assert_eq!(
            decide_target_submap(mons, ws_empty, win_none, layers_bars, "\"default\""),
            Some("empty")
        );
        assert_eq!(
            decide_target_submap(mons_special, ws_empty, win_none, layers_bars, "\"empty\""),
            Some("reset")
        );
        assert_eq!(
            decide_target_submap(mons, ws_empty, win_none, layers_media, "\"empty\""),
            Some("reset")
        );
        assert_eq!(
            decide_target_submap(mons, ws_empty, win_none, layers_rofi, "\"empty\""),
            Some("reset")
        );
        assert_eq!(
            decide_target_submap(mons, ws_busy, win_some, layers_bars, "\"empty\""),
            Some("reset")
        );
        assert_eq!(
            decide_target_submap(mons, ws_empty, win_none, layers_bars, "\"resize\""),
            None
        );
    }
}
