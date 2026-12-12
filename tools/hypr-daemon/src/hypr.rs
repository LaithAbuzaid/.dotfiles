use std::fs;
use std::io::{self, Read, Write};
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

#[derive(Debug, Clone)]
pub struct HyprSockets {
    pub signature: String,
    cmd_sock: PathBuf,
    event_sock: PathBuf,
}

fn valid_cmd_sock(dir: &Path) -> bool {
    fs::metadata(dir.join(".socket.sock"))
        .is_ok_and(|m| m.file_type().is_socket())
}

impl HyprSockets {
    pub fn discover() -> io::Result<Self> {
        let hypr_base = runtime_dir().join("hypr");
        if let Ok(sig) = std::env::var("HYPRLAND_INSTANCE_SIGNATURE") {
            let trimmed = sig.trim();
            if !trimmed.is_empty() {
                let inst_dir = hypr_base.join(trimmed);
                if valid_cmd_sock(&inst_dir) {
                    return Ok(Self {
                        signature: trimmed.to_string(),
                        cmd_sock: inst_dir.join(".socket.sock"),
                        event_sock: inst_dir.join(".socket2.sock"),
                    });
                }
            }
        }

        let mut best: Option<(SystemTime, String, PathBuf)> = None;
        if let Ok(entries) = fs::read_dir(&hypr_base) {
            for entry in entries.flatten() {
                let inst_dir = entry.path();
                if !valid_cmd_sock(&inst_dir) {
                    continue;
                }
                let sig = entry.file_name().to_string_lossy().into_owned();
                let mtime = fs::metadata(inst_dir.join(".socket.sock"))
                    .and_then(|m| m.modified())
                    .unwrap_or(SystemTime::UNIX_EPOCH);
                if best.as_ref().is_none_or(|(t, _, _)| mtime > *t) {
                    best = Some((mtime, sig, inst_dir));
                }
            }
        }

        if let Some((_, signature, inst_dir)) = best {
            return Ok(Self {
                signature,
                cmd_sock: inst_dir.join(".socket.sock"),
                event_sock: inst_dir.join(".socket2.sock"),
            });
        }

        Err(io::Error::new(
            io::ErrorKind::NotFound,
            "No active Hyprland socket found under XDG_RUNTIME_DIR/hypr",
        ))
    }

    pub fn connect_events(&self) -> io::Result<UnixStream> {
        let stream = UnixStream::connect(&self.event_sock)?;
        stream.set_nonblocking(true)?;
        Ok(stream)
    }

    pub fn request(&self, cmd: &str) -> io::Result<String> {
        let mut stream = UnixStream::connect(&self.cmd_sock)?;
        stream.set_read_timeout(Some(Duration::from_secs(2)))?;
        stream.set_write_timeout(Some(Duration::from_secs(2)))?;
        stream.write_all(cmd.as_bytes())?;
        stream.shutdown(std::net::Shutdown::Write)?;

        let mut buf = String::new();
        stream.read_to_string(&mut buf)?;
        Ok(buf)
    }

    pub fn batch_request(&self, cmds: &[&str]) -> io::Result<Vec<String>> {
        if cmds.is_empty() {
            return Ok(Vec::new());
        }
        let payload = format!("[[BATCH]]{}", cmds.join(" ; "));
        let raw = self.request(&payload)?;
        Ok(raw
            .split("\n\n\n")
            .map(|s| s.trim().to_string())
            .collect())
    }

    pub fn batch_owned(&self, cmds: &[String]) -> io::Result<String> {
        if cmds.is_empty() {
            return Ok(String::new());
        }
        let payload = format!("[[BATCH]]{}", cmds.join(" ; "));
        self.request(&payload)
    }
}

pub fn runtime_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty()) {
        return PathBuf::from(dir);
    }
    let uid = unsafe { libc::geteuid() };
    PathBuf::from(format!("/run/user/{uid}"))
}

pub fn daemon_socket_path() -> PathBuf {
    runtime_dir().join("hypr-daemon.sock")
}

pub fn gamemode_state_path() -> PathBuf {
    runtime_dir().join("hypr-gamemode.state")
}
