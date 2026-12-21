//! fili-term-daemon: keeps the terminal sessions of fili-term (ptys + screen state) alive between windows.
//! Started on demand by the window process; tiny and Qt-free on purpose.
#[path = "../../src/proto.rs"]
mod proto;
// The window uses the rest of it (the panel reads the buffer)
mod blocks;
mod foreground;
#[allow(dead_code)]
#[path = "../../src/logs.rs"]
mod logs;
mod pty_loop;
mod search;
mod session;
// The FFI calls of the shared logs and proto (local time, uid); the daemon uses none of the rest
#[allow(unsafe_code, dead_code)]
#[path = "../../src/sys.rs"]
mod sys;

fn main() {
    std::process::exit(session::run());
}
