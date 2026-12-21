// The calls into libc and Qt that have no safe Rust API: the only module with unsafe code outside the cxx-qt bridge
// (main.rs and the daemon's main.rs opt it in; the daemon builds without the Qt part), each block with the reason it is sound. Everything else uses the safe functions below.
use std::{
    ffi::CString,
    fs::File,
    os::fd::{FromRawFd, OwnedFd},
    path::Path,
};

/// The real user id of the process.
pub fn uid() -> u32 {
    // SAFETY: getuid takes no argument, cannot fail and touches no memory of ours
    unsafe { libc::getuid() }
}

/// `secs` (seconds since the epoch) in the local time zone: year, month (1-12), day, hours, minutes, seconds; None when
/// the C library cannot convert it.
pub fn local_time(secs: i64) -> Option<[i32; 6]> {
    // SAFETY: libc::tm is plain old data (integers and a pointer), for which all zeroes is a valid value
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    // SAFETY: both pointers come from references to live locals; localtime_r only writes into `tm`
    let ok = !unsafe { libc::localtime_r(&raw const secs, &raw mut tm) }.is_null();
    ok.then_some([tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec])
}

/// Hours, minutes and seconds of `secs` (seconds since the epoch) in the local time zone (midnight when it cannot be
/// converted).
pub fn local_hms(secs: i64) -> (i32, i32, i32) {
    let [_, _, _, h, m, s] = local_time(secs).unwrap_or_default();
    (h, m, s)
}

/// An inotify descriptor watching `dir` for `mask`, as a file: each successful read is a batch of events.
pub fn inotify(dir: &Path, mask: u32) -> Option<File> {
    let path = CString::new(dir.as_os_str().as_encoded_bytes()).ok()?;
    // SAFETY: inotify_init1 takes only flags; the result is checked before use
    let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
    if fd < 0 {
        return None;
    }
    // SAFETY: `fd` is a fresh descriptor that nothing else owns: the OwnedFd closes it when dropped
    let file = File::from(unsafe { OwnedFd::from_raw_fd(fd) });
    // SAFETY: `path` is a NUL-terminated string alive for the call; `fd` is open (owned by `file`)
    (unsafe { libc::inotify_add_watch(fd, path.as_ptr(), mask) } >= 0).then_some(file)
}

/// Sends SIGTERM to the process `pid`.
pub fn terminate(pid: u32) {
    let Ok(pid) = libc::pid_t::try_from(pid) else { return };
    // SAFETY: kill takes plain integers and touches no memory of ours
    unsafe { libc::kill(pid, libc::SIGTERM) };
}

/// Starts the program of `cmd` in a session of its own (setsid), so that it outlives the window and its terminal.
pub fn new_session(cmd: &mut std::process::Command) {
    use std::os::unix::process::CommandExt;
    // SAFETY: the hook runs in the child between fork and exec, where only async-signal-safe calls are allowed: setsid is
    // one, and the closure allocates nothing
    unsafe {
        cmd.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
}

#[cfg(feature = "gui")]
pub use qt::install_qt_message_handler;

#[cfg(feature = "gui")]
mod qt {
    use cxx_qt_lib::{QMessageLogContext, QString, QtMsgType};

    // Qt has no Rust API to install a message handler (cxx-qt-lib only formats messages), so the function is declared here
    // by its symbol in libQt6Core: qInstallMessageHandler(QtMessageHandler), whose handler takes (QtMsgType, const
    // QMessageLogContext &, const QString &): C++ references are plain pointers in the C calling convention, and QtMsgType
    // is an int. The symbol is checked at link time: if a Qt version renames it, the build fails instead of silently losing
    // the messages.
    pub type QtHandler = extern "C" fn(QtMsgType, &QMessageLogContext<'_>, &QString);

    unsafe extern "C" {
        #[link_name = "_Z22qInstallMessageHandlerPFv9QtMsgTypeRK18QMessageLogContextRK7QStringE"]
        fn q_install_message_handler(handler: Option<QtHandler>) -> Option<QtHandler>;
    }

    /// Makes `handler` receive every message of Qt from now on.
    pub fn install_qt_message_handler(handler: QtHandler) {
        // SAFETY: the signature matches the C++ declaration (see above); the handler is a plain function, valid for the
        // whole program, and Qt may call it from any thread, which it supports (it only takes locks of its own)
        unsafe { q_install_message_handler(Some(handler)) };
    }
}
