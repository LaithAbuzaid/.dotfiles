//! Pure-std zero-GTK CLI & Waybar streaming client for the resident `hypr-panel` daemon.

use std::collections::HashMap;
use std::env;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};
use std::thread;
use std::time::Duration;

fn runtime_dir() -> PathBuf {
    env::var_os("XDG_RUNTIME_DIR")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

fn socket_path() -> PathBuf {
    let dir = runtime_dir();
    if dir == PathBuf::from("/tmp") {
        let uid = env::var("UID").unwrap_or_else(|_| "1000".to_string());
        dir.join(format!("hypr-panel-{uid}.sock"))
    } else {
        dir.join("hypr-panel.sock")
    }
}

fn print_help() {
    println!(
        "\
hypr-panel-ctl — Zero-GTK CLI & streaming Waybar client for hypr-panel

USAGE:
  hypr-panel-ctl toggle [media|audio]        Toggle Media or Audio popover (<2ms)
  hypr-panel-ctl waybar [--once] [N]         Stream (or print --once) Waybar JSON (max length N, default 34)
  hypr-panel-ctl action <cmd> [value]        Media action (play-pause, next, previous, shuffle, loop, seek, volume)
  hypr-panel-ctl mpd <vol +N|-N|toggle|next|prev>  Silent MPD-only control (knob / DPI button)
  hypr-panel-ctl switch-playlist <name>      Atomically switch MPD playlist (MixOfAll, Headrape, Calm)
  hypr-panel-ctl reload-theme                Trigger live CSS reload
  hypr-panel-ctl status-json                 Print active media JSON
  hypr-panel-ctl audio-json                  Print native PipeWire/Pulse audio snapshot JSON
  hypr-panel-ctl theme-info                  Print live theme diagnostics JSON
  hypr-panel-ctl layout-info                 Print live card/art geometry JSON"
    );
}

fn send_request(cmd: &str) -> io::Result<String> {
    let mut stream = UnixStream::connect(socket_path())?;
    stream.set_read_timeout(Some(Duration::from_secs(5)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    stream.write_all(cmd.as_bytes())?;
    if !cmd.ends_with('\n') {
        stream.write_all(b"\n")?;
    }
    stream.flush()?;
    let mut resp = String::new();
    stream.read_to_string(&mut resp)?;
    Ok(resp)
}

fn ensure_daemon_started() -> bool {
    let _ = Command::new("systemctl")
        .args(["--user", "start", "hypr-panel.service"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();

    let path = socket_path();
    for _ in 0..30 {
        if UnixStream::connect(&path).is_ok() {
            return true;
        }
        thread::sleep(Duration::from_millis(50));
    }
    false
}

fn write_stdout_line(line: &str) -> bool {
    let mut out = io::stdout().lock();
    if out.write_all(line.as_bytes()).is_err() {
        return false;
    }
    if !line.ends_with('\n') && out.write_all(b"\n").is_err() {
        return false;
    }
    out.flush().is_ok()
}

fn cmd_toggle(target: &str) -> i32 {
    let msg = match target {
        "audio" => "TOGGLE_AUDIO",
        "media" | "" => "TOGGLE_MEDIA",
        other => {
            eprintln!("Unknown toggle target '{other}' (expected media or audio)");
            return 2;
        }
    };
    match send_request(msg) {
        Ok(r) if r.trim() == "OK" => 0,
        _ => {
            if ensure_daemon_started()
                && let Ok(r) = send_request(msg)
                && r.trim() == "OK"
            {
                return 0;
            }
            1
        }
    }
}

fn cmd_waybar(args: &[String]) -> i32 {
    let mut max_len = 34usize;
    let mut once = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--once" => once = true,
            "--max-len" => {
                i += 1;
                let Some(raw) = args.get(i) else {
                    eprintln!("Error: --max-len requires an integer");
                    return 2;
                };
                let Ok(n) = raw.parse::<usize>() else {
                    eprintln!("Error: invalid --max-len: {raw}");
                    return 2;
                };
                max_len = n;
            }
            other => {
                if let Ok(n) = other.parse::<usize>() {
                    max_len = n;
                } else {
                    eprintln!("Error: unknown waybar flag: {other}");
                    return 2;
                }
            }
        }
        i += 1;
    }

    if once {
        match send_request(&format!("WAYBAR_ONCE {max_len}")) {
            Ok(resp) if !resp.trim().is_empty() => {
                println!("{}", resp.trim());
                return 0;
            }
            _ => {
                println!(r#"{{"text":"","class":"stopped"}}"#);
                return 0;
            }
        }
    }

    let mut printed_anything = false;
    let mut last_line = String::new();
    let mut backoff_ms = 200u64;

    loop {
        match UnixStream::connect(socket_path()) {
            Ok(mut stream) => {
                let _ = stream.set_read_timeout(None);
                let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
                if stream
                    .write_all(format!("WAYBAR {max_len}\n").as_bytes())
                    .is_ok()
                    && stream.flush().is_ok()
                {
                    backoff_ms = 200;
                    let mut reader = BufReader::new(stream);
                    let mut line = String::new();
                    loop {
                        line.clear();
                        match reader.read_line(&mut line) {
                            Ok(0) | Err(_) => break,
                            Ok(_) => {
                                let trimmed = line.trim();
                                if trimmed.is_empty() {
                                    continue;
                                }
                                if trimmed != last_line {
                                    if !write_stdout_line(trimmed) {
                                        return 0;
                                    }
                                    last_line = trimmed.to_string();
                                    printed_anything = true;
                                }
                            }
                        }
                    }
                }
            }
            Err(_) => {
                if !printed_anything {
                    let stopped = r#"{"text":"","class":"stopped"}"#;
                    if !write_stdout_line(stopped) {
                        return 0;
                    }
                    last_line = stopped.to_string();
                    printed_anything = true;
                }
            }
        }
        thread::sleep(Duration::from_millis(backoff_ms));
        backoff_ms = (backoff_ms * 2).min(1000);
    }
}

fn mpd_fallback(args: &[&str]) -> bool {
    let host = env::var("MPD_HOST").unwrap_or_else(|_| "127.0.0.1".to_string());
    let (pw, host_clean) = match host.split_once('@') {
        Some((p, h)) if !p.is_empty() => (Some(p.to_string()), h.to_string()),
        Some((_, h)) => (None, h.to_string()),
        None => (None, host),
    };
    let port: u16 = env::var("MPD_PORT")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(6600);

    let connect = || -> Option<(BufReader<TcpStream>, TcpStream)> {
        let addr: SocketAddr = (host_clean.as_str(), port).to_socket_addrs().ok()?.next()?;
        let s = TcpStream::connect_timeout(&addr, Duration::from_millis(1200)).ok()?;
        let _ = s.set_read_timeout(Some(Duration::from_millis(1200)));
        let _ = s.set_write_timeout(Some(Duration::from_millis(1200)));
        let w = s.try_clone().ok()?;
        let mut r = BufReader::new(s);
        let mut banner = String::new();
        r.read_line(&mut banner).ok()?;
        if !banner.starts_with("OK MPD") {
            return None;
        }
        if let Some(ref p) = pw {
            let mut wr = w.try_clone().ok()?;
            let esc = p.replace('\\', "\\\\").replace('"', "\\\"");
            writeln!(wr, "password \"{esc}\"").ok()?;
            wr.flush().ok()?;
            let mut line = String::new();
            loop {
                line.clear();
                if r.read_line(&mut line).ok()? == 0 {
                    return None;
                }
                let tr = line.trim();
                if tr == "OK" {
                    break;
                }
                if tr.starts_with("ACK ") {
                    return None;
                }
            }
        }
        Some((r, w))
    };

    let run_cmds = |r: &mut BufReader<TcpStream>, w: &mut TcpStream, cmds: &[&str]| -> Option<HashMap<String, String>> {
        if cmds.len() == 1 {
            writeln!(w, "{}", cmds[0]).ok()?;
        } else {
            writeln!(w, "command_list_begin").ok()?;
            for c in cmds {
                writeln!(w, "{c}").ok()?;
            }
            writeln!(w, "command_list_end").ok()?;
        }
        w.flush().ok()?;
        let mut map = HashMap::new();
        let mut line = String::new();
        loop {
            line.clear();
            if r.read_line(&mut line).ok()? == 0 {
                return None;
            }
            let tr = line.trim_end_matches(&['\r', '\n'][..]);
            if tr == "OK" {
                return Some(map);
            }
            if tr.starts_with("ACK ") {
                return None;
            }
            if let Some((k, v)) = tr.split_once(':') {
                map.entry(k.trim().to_string())
                    .or_insert_with(|| v.trim_start().to_string());
            }
        }
    };

    match args {
        ["toggle"] => {
            let mut conn = connect();
            if conn.is_none() {
                let _ = Command::new("systemctl")
                    .args(["--user", "start", "mpd.service"])
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status();
                for _ in 0..20 {
                    thread::sleep(Duration::from_millis(100));
                    conn = connect();
                    if conn.is_some() {
                        break;
                    }
                }
            }
            let Some((mut r, mut w)) = conn else {
                return false;
            };
            let Some(st) = run_cmds(&mut r, &mut w, &["status"]) else {
                return false;
            };
            let qlen = st
                .get("playlistlength")
                .and_then(|v| v.parse::<usize>().ok())
                .unwrap_or(0);
            if qlen == 0 {
                run_cmds(&mut r, &mut w, &["load \"MixOfAll\"", "random 1", "play"]).is_some()
            } else if st.get("state").is_some_and(|s| s == "play") {
                run_cmds(&mut r, &mut w, &["pause 1"]).is_some()
            } else {
                run_cmds(&mut r, &mut w, &["pause 0"]).is_some()
                    || run_cmds(&mut r, &mut w, &["play"]).is_some()
            }
        }
        ["next"] => connect()
            .and_then(|(mut r, mut w)| run_cmds(&mut r, &mut w, &["next"]))
            .is_some(),
        ["prev"] | ["previous"] => connect()
            .and_then(|(mut r, mut w)| run_cmds(&mut r, &mut w, &["previous"]))
            .is_some(),
        ["vol", delta_raw] => {
            let Ok(delta) = delta_raw.parse::<i32>() else {
                return false;
            };
            let Some((mut r, mut w)) = connect() else {
                return false;
            };
            let Some(st) = run_cmds(&mut r, &mut w, &["status"]) else {
                return false;
            };
            let Some(cur) = st.get("volume").and_then(|v| v.parse::<i32>().ok()) else {
                return false;
            };
            let nxt = (cur + delta).clamp(0, 100);
            run_cmds(&mut r, &mut w, &[&format!("setvol {nxt}")]).is_some()
        }
        _ => false,
    }
}

fn cmd_mpd(args: &[String]) -> i32 {
    let sub = args.first().map(String::as_str).unwrap_or("");
    let val = args.get(1).map(String::as_str);

    let msg = match (sub, val) {
        ("vol", Some(delta)) => format!("MPD_VOL {delta}"),
        ("up", d) => format!("MPD_VOL +{}", d.unwrap_or("2")),
        ("down", d) => format!("MPD_VOL -{}", d.unwrap_or("2")),
        ("toggle", _) => "MPD_TOGGLE".to_string(),
        ("next", _) => "MPD_NEXT".to_string(),
        ("prev", _) | ("previous", _) => "MPD_PREV".to_string(),
        _ => {
            eprintln!("Usage: hypr-panel-ctl mpd <vol +N|-N | toggle | next | prev>");
            return 2;
        }
    };

    if let Ok(resp) = send_request(&msg) {
        return if resp.trim() == "OK" { 0 } else { 1 };
    }

    let ok = match (sub, val) {
        ("vol", Some(d)) => mpd_fallback(&["vol", d]),
        ("up", d) => mpd_fallback(&["vol", &format!("+{}", d.unwrap_or("2"))]),
        ("down", d) => mpd_fallback(&["vol", &format!("-{}", d.unwrap_or("2"))]),
        ("toggle", _) => mpd_fallback(&["toggle"]),
        ("next", _) => mpd_fallback(&["next"]),
        ("prev", _) | ("previous", _) => mpd_fallback(&["prev"]),
        _ => false,
    };
    if ok { 0 } else { 1 }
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
        "toggle" => cmd_toggle(args.get(1).map(String::as_str).unwrap_or("media")),
        "waybar" => cmd_waybar(&args[1..]),
        "reload-theme" => {
            let _ = send_request("RELOAD_THEME");
            0
        }
        "action" => {
            let act = args.get(1).map(String::as_str).unwrap_or("play-pause");
            let val = args.get(2).map(String::as_str);
            let msg = match val {
                Some(v) if !v.is_empty() => format!("ACTION {act} {v}"),
                _ => format!("ACTION {act}"),
            };
            match send_request(&msg) {
                Ok(r) if r.trim() == "OK" => 0,
                Ok(_) => 1,
                Err(_) => match (act, val) {
                    ("play-pause", _) if mpd_fallback(&["toggle"]) => 0,
                    ("next", _) if mpd_fallback(&["next"]) => 0,
                    ("previous", _) if mpd_fallback(&["prev"]) => 0,
                    _ => 1,
                },
            }
        }
        "mpd" => cmd_mpd(&args[1..]),
        "switch-playlist" => {
            let Some(pl) = args.get(1).map(String::as_str) else {
                eprintln!("Error: switch-playlist requires a playlist name");
                return ExitCode::from(2);
            };
            match send_request(&format!("SWITCH_PLAYLIST {pl}")) {
                Ok(r) if r.trim() == "OK" => 0,
                _ => 1,
            }
        }
        "status-json" | "audio-json" | "theme-info" | "layout-info" => {
            let verb = match cmd {
                "status-json" => "STATUS_JSON",
                "audio-json" => "AUDIO_JSON",
                "theme-info" => "THEME_INFO",
                _ => "LAYOUT_INFO",
            };
            match send_request(verb) {
                Ok(r) => {
                    print!("{r}");
                    0
                }
                Err(e) => {
                    eprintln!("hypr-panel daemon unavailable: {e}");
                    1
                }
            }
        }
        other => {
            eprintln!("Unknown subcommand: {other}");
            print_help();
            2
        }
    };

    ExitCode::from(code as u8)
}
