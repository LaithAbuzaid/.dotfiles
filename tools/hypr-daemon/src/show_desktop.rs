use crate::hypr::{HyprSockets, runtime_dir};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::PathBuf;

pub fn run(dry_run: bool) -> i32 {
    let Ok(socks) = HyprSockets::discover() else {
        eprintln!("hypr-daemon show-desktop: Hyprland socket unavailable");
        return 1;
    };

    let Ok(parts) = socks.batch_request(&["j/monitors", "j/workspaces", "j/workspacerules"])
    else {
        eprintln!("hypr-daemon show-desktop: Hyprland IPC batch failed");
        return 1;
    };
    if parts.len() < 3 {
        eprintln!("hypr-daemon show-desktop: incomplete IPC batch response");
        return 1;
    }

    let Some(plan) = plan_show_desktop(&parts[0], &parts[1], &parts[2]) else {
        return 0;
    };

    let state_file = state_file_path(&socks.signature, &plan.monitor_name);
    let saved = fs::read_to_string(&state_file).ok();
    let (action, target_ws, state_op) = resolve_transition(&plan, saved.as_deref());

    if dry_run {
        println!(
            "monitor={} cur_ws={} active_windows={} action={} target_ws={:?}",
            plan.monitor_name, plan.cur_ws, plan.active_windows, action, target_ws
        );
        return 0;
    }

    match state_op {
        StateOp::Write(prev, temp) => {
            let _ = fs::write(&state_file, format!("prev_ws={prev}\ndesktop_ws={temp}\n"));
        }
        StateOp::Remove => {
            let _ = fs::remove_file(&state_file);
        }
        StateOp::Keep => {}
    }

    let Some(ws) = target_ws else {
        return 0;
    };

    let cmd = format!("dispatch hl.dsp.focus({{ workspace = {ws}, on_current_monitor = true }})");
    match socks.request(&cmd) {
        Ok(resp) if resp.trim() == "ok" || resp.is_empty() => 0,
        Ok(resp) => {
            eprintln!("hypr-daemon show-desktop: unexpected IPC reply: {resp}");
            1
        }
        Err(err) => {
            eprintln!("hypr-daemon show-desktop: IPC error: {err}");
            1
        }
    }
}

#[derive(Debug, Clone)]
struct MonitorInfo {
    name: String,
    description: String,
    active_ws: i64,
    focused: bool,
}

#[derive(Debug)]
struct DesktopPlan {
    monitor_name: String,
    cur_ws: i64,
    active_windows: u64,
    occupied_ws: HashSet<i64>,
    other_active_ws: HashSet<i64>,
    desktop_ws: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StateOp {
    Write(i64, i64),
    Remove,
    Keep,
}

fn state_file_path(sig: &str, mon_name: &str) -> PathBuf {
    let safe_sig = if sig.is_empty() { "default" } else { sig };
    let safe_mon: String = mon_name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    runtime_dir().join(format!("hypr-show-desktop-{safe_sig}-{safe_mon}.state"))
}

fn monitor_matches(mon: &MonitorInfo, sel: &str) -> bool {
    let r = sel.trim();
    if r.is_empty() {
        return false;
    }
    if r == mon.name {
        return true;
    }
    if let Some(rest) = r.strip_prefix("desc:") {
        return mon.description.starts_with(rest.trim());
    }
    false
}

fn plan_show_desktop(
    monitors_json: &str,
    workspaces_json: &str,
    rules_json: &str,
) -> Option<DesktopPlan> {
    let monitors_v: Value = serde_json::from_str(monitors_json).ok()?;
    let workspaces_v: Value = serde_json::from_str(workspaces_json).ok()?;
    let rules_v: Value = serde_json::from_str(rules_json).ok()?;

    let connected: Vec<MonitorInfo> = monitors_v
        .as_array()?
        .iter()
        .filter(|m| m.get("disabled").and_then(Value::as_bool) != Some(true))
        .filter_map(|m| {
            Some(MonitorInfo {
                name: m.get("name").and_then(Value::as_str)?.to_string(),
                description: m
                    .get("description")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                active_ws: m
                    .get("activeWorkspace")
                    .and_then(|w| w.get("id"))
                    .and_then(Value::as_i64)?,
                focused: m.get("focused").and_then(Value::as_bool) == Some(true),
            })
        })
        .collect();

    let mon = connected.iter().find(|m| m.focused)?;

    let mut ws_windows: HashMap<i64, u64> = HashMap::new();
    let mut occupied_ws = HashSet::new();
    if let Some(arr) = workspaces_v.as_array() {
        for w in arr {
            let Some(id) = w.get("id").and_then(Value::as_i64) else {
                continue;
            };
            let wins = w.get("windows").and_then(Value::as_u64).unwrap_or(0);
            ws_windows.insert(id, wins);
            if wins > 0 {
                occupied_ws.insert(id);
            }
        }
    }

    let active_windows = *ws_windows.get(&mon.active_ws).unwrap_or(&0);
    let other_active_ws: HashSet<i64> = connected
        .iter()
        .filter(|m| m.name != mon.name)
        .map(|m| m.active_ws)
        .collect();

    // Last matching enabled rule per workspaceString.
    let mut last_rule_monitor: HashMap<i64, String> = HashMap::new();
    if let Some(arr) = rules_v.as_array() {
        for r in arr {
            if r.get("enabled").and_then(Value::as_bool) == Some(false) {
                continue;
            }
            let ws_str = r
                .get("workspaceString")
                .and_then(Value::as_str)
                .unwrap_or("");
            let Ok(ws_id) = ws_str.trim().parse::<i64>() else {
                continue;
            };
            let rule_mon = r.get("monitor").and_then(Value::as_str).unwrap_or("").trim();
            if !rule_mon.is_empty() {
                last_rule_monitor.insert(ws_id, rule_mon.to_string());
            }
        }
    }

    let desktop_ws = if active_windows == 0 {
        None
    } else {
        (1..=5).find(|id| {
            if *id == mon.active_ws
                || occupied_ws.contains(id)
                || other_active_ws.contains(id)
            {
                return false;
            }
            match last_rule_monitor.get(id) {
                None => true,
                Some(rule_mon) => {
                    monitor_matches(mon, rule_mon)
                        || !connected.iter().any(|m| monitor_matches(m, rule_mon))
                }
            }
        })
    };

    Some(DesktopPlan {
        monitor_name: mon.name.clone(),
        cur_ws: mon.active_ws,
        active_windows,
        occupied_ws,
        other_active_ws,
        desktop_ws,
    })
}

fn parse_state_file(raw: &str) -> (Option<i64>, Option<i64>) {
    let mut prev = None;
    let mut desk = None;
    for line in raw.lines() {
        if let Some((k, v)) = line.split_once('=') {
            match k.trim() {
                "prev_ws" => prev = v.trim().parse::<i64>().ok().filter(|&n| n >= 1),
                "desktop_ws" => desk = v.trim().parse::<i64>().ok().filter(|&n| n >= 1),
                _ => {}
            }
        }
    }
    (prev, desk)
}

fn resolve_transition(plan: &DesktopPlan, saved: Option<&str>) -> (&'static str, Option<i64>, StateOp) {
    if plan.active_windows == 0 {
        if let Some(raw) = saved
            && let (Some(prev), Some(desk)) = parse_state_file(raw)
            && plan.cur_ws == desk
            && plan.occupied_ws.contains(&prev)
            && !plan.other_active_ws.contains(&prev)
        {
            return ("restore", Some(prev), StateOp::Remove);
        }
        return ("clear-stale", None, StateOp::Remove);
    }

    if let Some(ws) = plan.desktop_ws {
        return ("hide", Some(ws), StateOp::Write(plan.cur_ws, ws));
    }

    ("no-empty-workspace", None, StateOp::Keep)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn respects_other_active_desc_rules_and_unplugged_fallback() {
        let mons = r#"[
            {"name":"DP-1","description":"LG Electronics LG ULTRAGEAR","focused":true,"disabled":false,"activeWorkspace":{"id":1}},
            {"name":"HDMI-A-1","description":"DELL S2240M","focused":false,"disabled":false,"activeWorkspace":{"id":4}}
        ]"#;
        // ws 1 occupied, ws 2 bound by desc prefix to HDMI-A-1, ws 3 bound to unplugged DP-9 (eligible!), ws 4 active on HDMI-A-1
        let wss = r#"[{"id":1,"windows":2},{"id":2,"windows":0},{"id":3,"windows":0},{"id":4,"windows":0}]"#;
        let rules = r#"[
            {"workspaceString":"2","monitor":"desc:DELL","enabled":true},
            {"workspaceString":"3","monitor":"DP-9","enabled":true}
        ]"#;

        let plan = plan_show_desktop(mons, wss, rules).unwrap();
        let (act, target, sop) = resolve_transition(&plan, None);
        assert_eq!(act, "hide");
        assert_eq!(target, Some(3));
        assert_eq!(sop, StateOp::Write(1, 3));

        // Now focused on ws 3 with 0 windows and saved prev_ws=1 desktop_ws=3 -> restore to 1.
        let mons2 = r#"[
            {"name":"DP-1","description":"LG Electronics LG ULTRAGEAR","focused":true,"disabled":false,"activeWorkspace":{"id":3}},
            {"name":"HDMI-A-1","description":"DELL S2240M","focused":false,"disabled":false,"activeWorkspace":{"id":4}}
        ]"#;
        let wss2 = r#"[{"id":1,"windows":2},{"id":3,"windows":0}]"#;
        let plan2 = plan_show_desktop(mons2, wss2, rules).unwrap();
        let (act2, target2, sop2) = resolve_transition(&plan2, Some("prev_ws=1\ndesktop_ws=3\n"));
        assert_eq!(act2, "restore");
        assert_eq!(target2, Some(1));
        assert_eq!(sop2, StateOp::Remove);

        // If prev_ws is now active on another monitor, do not steal it -> clear-stale no-op.
        let mons3 = r#"[
            {"name":"DP-1","description":"LG Electronics LG ULTRAGEAR","focused":true,"disabled":false,"activeWorkspace":{"id":3}},
            {"name":"HDMI-A-1","description":"DELL S2240M","focused":false,"disabled":false,"activeWorkspace":{"id":1}}
        ]"#;
        let plan3 = plan_show_desktop(mons3, wss2, rules).unwrap();
        let (act3, target3, sop3) = resolve_transition(&plan3, Some("prev_ws=1\ndesktop_ws=3\n"));
        assert_eq!(act3, "clear-stale");
        assert_eq!(target3, None);
        assert_eq!(sop3, StateOp::Remove);
    }
}
