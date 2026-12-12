//! Entrypoint for the resident `hypr-panel` GTK4 layer-shell daemon.

mod art;
mod audio;
mod ipc;
mod mpd;
mod mpris;
mod state;
mod theme;
mod ui;

use std::process::ExitCode;

fn main() -> ExitCode {
    let code = ui::run_daemon();
    ExitCode::from(code as u8)
}
