//! CLI entrypoint for `hypr-media`: resident GTK4 layer-shell daemon, toggle, Waybar stream, and controls.

mod ipc;
mod mpd;
mod mpris;
mod state;
mod theme;
mod ui;

use std::env;
use std::process::ExitCode;

fn print_help() {
    println!(
        "\
hypr-media — Native GTK4 layer-shell media popover & event-driven MPD/MPRIS backend

USAGE:
  hypr-media daemon                   Start the resident GTK4 daemon
  hypr-media toggle                   Toggle the popover window instantaneously (<10ms)
  hypr-media waybar [--once] [N]      Stream (or print --once) Waybar JSON (max length N, default 34)
  hypr-media action <cmd> [value]     Execute action (play-pause, next, previous, shuffle, loop, seek, volume)
  hypr-media switch-playlist <name>   Atomically switch MPD playlist (MixOfAll, Headrape, Calm)
  hypr-media reload-theme             Reload ~/.config/hypr/themes/current/popover-colors.css live
  hypr-media status-json              Print active media state as JSON
  hypr-media theme-info               Print live theme & daemon diagnostics as JSON"
    );
}

fn parse_waybar_args(args: &[String]) -> Result<(usize, bool), String> {
    let mut max_len = 34usize;
    let mut once = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--once" => once = true,
            "--max-len" => {
                i += 1;
                let raw = args
                    .get(i)
                    .ok_or_else(|| "--max-len requires an integer".to_string())?;
                max_len = raw
                    .parse::<usize>()
                    .map_err(|_| format!("invalid --max-len: {raw}"))?;
            }
            other => {
                if let Ok(n) = other.parse::<usize>() {
                    max_len = n;
                } else {
                    return Err(format!("unknown waybar flag: {other}"));
                }
            }
        }
        i += 1;
    }
    Ok((max_len, once))
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let Some(cmd) = args.first().map(String::as_str) else {
        print_help();
        return ExitCode::SUCCESS;
    };

    let code = match cmd {
        "-h" | "--help" | "help" => {
            print_help();
            0
        }
        "daemon" => ui::run_daemon(),
        "toggle" => ipc::client_toggle(),
        "reload-theme" => ipc::client_reload_theme(),
        "status-json" => ipc::client_status_json(),
        "theme-info" => ipc::client_theme_info(),
        "waybar" => match parse_waybar_args(&args[1..]) {
            Ok((max_len, once)) => ipc::client_waybar(max_len, once),
            Err(e) => {
                eprintln!("Error: {e}");
                2
            }
        },
        "action" => {
            let act = args.get(1).map(String::as_str).unwrap_or("play-pause");
            let val = args.get(2).map(String::as_str);
            ipc::client_action(act, val)
        }
        "switch-playlist" => {
            let Some(pl) = args.get(1).map(String::as_str) else {
                eprintln!("Error: switch-playlist requires a playlist name");
                return ExitCode::from(2);
            };
            ipc::client_switch_playlist(pl)
        }
        other => {
            eprintln!("Unknown subcommand: {other}");
            print_help();
            2
        }
    };

    ExitCode::from(code as u8)
}
