use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

/// Blocks `SIGINT` and `SIGTERM` and converts them into readable self-pipe events
/// so the daemon never allocates or runs complex logic inside a signal handler.
pub struct SignalWatcher {
    read_fd: OwnedFd,
}

static mut PIPE_WRITE_FD: libc::c_int = -1;

extern "C" fn handle_signal(_sig: libc::c_int) {
    let fd = unsafe { PIPE_WRITE_FD };
    if fd >= 0 {
        let byte = [1u8; 1];
        unsafe {
            libc::write(fd, byte.as_ptr().cast(), 1);
        }
    }
}

impl SignalWatcher {
    pub fn install() -> io::Result<Self> {
        let mut fds = [0i32; 2];
        if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_NONBLOCK | libc::O_CLOEXEC) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let read_fd = unsafe { OwnedFd::from_raw_fd(fds[0]) };
        let write_fd = fds[1];
        unsafe {
            PIPE_WRITE_FD = write_fd;
        }

        let mut sa: libc::sigaction = unsafe { std::mem::zeroed() };
        sa.sa_sigaction = handle_signal as *const () as usize;
        sa.sa_flags = libc::SA_RESTART;
        unsafe {
            libc::sigemptyset(&mut sa.sa_mask);
            libc::sigaction(libc::SIGINT, &sa, std::ptr::null_mut());
            libc::sigaction(libc::SIGTERM, &sa, std::ptr::null_mut());
            libc::signal(libc::SIGPIPE, libc::SIG_IGN);
        }

        Ok(Self { read_fd })
    }

    pub fn raw_fd(&self) -> libc::c_int {
        self.read_fd.as_raw_fd()
    }
}
