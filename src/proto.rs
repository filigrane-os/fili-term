#![allow(dead_code)] // shared by the window and the daemon, each uses its half
//! Wire protocol between the session daemon and the window (src/gui/terminal.rs reads and writes it).
//!
//! Every message is `u32 length (LE) | u8 kind | payload`, the length counting the kind byte and the payload.
//! Integers are little-endian. Strings are `u16 length | UTF-8 bytes`.

use std::io::{self, Read, Write};

// Window → daemon
/// New session: u16 cols, u16 rows, u16 cell width, u16 cell height, string cwd, u8 argc, argc × string, then an
/// optional u8 of options (`NEW_PRIMARY_SCREEN`).
pub const NEW: u8 = 1;
/// Option of NEW: the first switch to the alternate screen is ignored, so that a client drawing a whole screen (herdr's
/// terminal attach) draws on the main one, above the history printed before it
pub const NEW_PRIMARY_SCREEN: u8 = 1;
/// Attach to a living session: u32 id, u16 cols, u16 rows, u16 cell width, u16 cell height.
pub const ATTACH: u8 = 2;
/// Bytes for the pty (keys, paste, mouse reports): raw payload.
pub const INPUT: u8 = 3;
/// u16 cols, u16 rows, u16 cell width, u16 cell height.
pub const RESIZE: u8 = 4;
/// u8 kind (0 delta, 1 page up, 2 page down, 3 top, 4 bottom, 5 previous command, 6 next command), i32 lines (delta,
/// positive = back in history).
pub const SCROLL: u8 = 5;
/// End the session (hang up its shell).
pub const CLOSE: u8 = 6;
/// List the sessions: answered by `TEXT`.
pub const LIST: u8 = 7;
/// The last frame is on screen: the daemon sends the next one only after this (frames never pile up in the window).
pub const ACK: u8 = 8;
/// Text of a command block: u32 request, u32 block id, u8 part (0 output, 1 whole block). Answered by `BLOCK_TEXT`.
pub const TEXT_OF: u8 = 9;
/// Colours of the window, answered to the programs that ask (OSC 4/10/11): 18 × u32 (16 ANSI, text, background).
pub const PALETTE: u8 = 30;
/// One-shot, on a connection of its own: types text at the prompt of a session (`fili-term send`), without Enter:
/// u32 session id, then the UTF-8 text.
pub const SEND: u8 = 31;
/// One-shot: u32 session id, u8 what (0 the blocks as JSON, 1 a block's output, 2 the whole block), u32 block id (0:
/// the last command). Answered by `TEXT`, or `ERROR`.
pub const QUERY: u8 = 32;

/// Search in the history: u8 op (0 new search, 1 next match, 2 previous match, 3 close), then for op 0 the UTF-8 text.
/// The matches on screen come in each `FRAME`, the count in `SEARCH_STATE`.
pub const SEARCH: u8 = 33;
/// Text between two cells of the history (a selection reaching past the screen): u32 request, i32 start line, u16 start
/// column, i32 end line, u16 end column (lines as the grid numbers them: 0 the top of the screen, negative in the
/// history), then optionally u8 1 for a block selection (the same columns of each line). Answered by `BLOCK_TEXT`.
pub const TEXT_LINES: u8 = 34;

// Daemon → window
/// u32 id of the session this connection is attached to.
pub const SESSION: u8 = 10;
/// Screen update, see `daemon::encode_frame`.
pub const FRAME: u8 = 11;
/// Window title (string).
pub const TITLE: u8 = 12;
/// The shell exited: i32 status.
pub const EXIT: u8 = 13;
pub const BELL: u8 = 14;
/// Text for the clipboard (OSC 52): string.
pub const CLIPBOARD: u8 = 15;
/// Plain text answer (LIST): raw UTF-8.
pub const TEXT: u8 = 16;
/// A command block changed: u32 id, u8 state (0 prompt, 1 running, 2 done), i32 exit status (`i32::MIN`: none),
/// u32 duration in ms (`u32::MAX`: none), string command line, string working directory.
pub const BLOCK: u8 = 17;
/// Working directory of the shell (OSC 7): string.
pub const CWD: u8 = 18;
/// Answer to `TEXT_OF`: u32 request, then the UTF-8 text (empty: no such block any more).
pub const BLOCK_TEXT: u8 = 19;
/// A one-shot request failed: string reason.
pub const ERROR: u8 = 20;
/// State of the search: u32 matches found, u32 position of the current one (1-based, 0: none), u8 active.
pub const SEARCH_STATE: u8 = 21;
/// Process in the foreground of the terminal: u32 pid, then its name (UTF-8; the shell at its prompt).
pub const FOREGROUND: u8 = 22;

pub fn read_msg(r: &mut impl Read) -> io::Result<(u8, Vec<u8>)> {
    let mut len = [0u8; 4];
    r.read_exact(&mut len)?;
    let len = u32::from_le_bytes(len) as usize;
    if len == 0 || len > 64 << 20 {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "bad message length"));
    }
    let mut buf = vec![0u8; len];
    r.read_exact(&mut buf)?;
    let kind = buf.remove(0);
    Ok((kind, buf))
}

pub fn write_msg(w: &mut impl Write, kind: u8, payload: &[u8]) -> io::Result<()> {
    let mut out = Vec::with_capacity(payload.len() + 5);
    let len = u32::try_from(payload.len() + 1).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "message too long"))?;
    out.extend_from_slice(&len.to_le_bytes());
    out.push(kind);
    out.extend_from_slice(payload);
    w.write_all(&out)
}

/// Little cursor over a payload.
pub struct Reader<'a> {
    buf: &'a [u8],
}

impl<'a> Reader<'a> {
    pub fn new(buf: &'a [u8]) -> Self {
        Self { buf }
    }
    fn take(&mut self, n: usize) -> io::Result<&'a [u8]> {
        if self.buf.len() < n {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "short payload"));
        }
        let (a, b) = self.buf.split_at(n);
        self.buf = b;
        Ok(a)
    }
    pub fn u8(&mut self) -> io::Result<u8> {
        Ok(self.take(1)?[0])
    }
    pub fn u16(&mut self) -> io::Result<u16> {
        Ok(u16::from_le_bytes(self.take(2)?.try_into().unwrap()))
    }
    pub fn u32(&mut self) -> io::Result<u32> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    pub fn i32(&mut self) -> io::Result<i32> {
        Ok(i32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    pub fn rest(&mut self) -> &'a [u8] {
        std::mem::take(&mut self.buf)
    }
    pub fn string(&mut self) -> io::Result<String> {
        let n = self.u16()? as usize;
        Ok(String::from_utf8_lossy(self.take(n)?).into_owned())
    }
}

pub fn put_u16(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}
pub fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}
pub fn put_i32(out: &mut Vec<u8>, v: i32) {
    out.extend_from_slice(&v.to_le_bytes());
}
pub fn put_string(out: &mut Vec<u8>, s: &str) {
    let b = &s.as_bytes()[..s.len().min(u16::MAX as usize)];
    put_u16(out, u16::try_from(b.len()).unwrap_or(u16::MAX));
    out.extend_from_slice(b);
}

/// Path of the daemon's socket: `$XDG_RUNTIME_DIR/fili-term/daemon.sock`.
pub fn runtime_dir() -> std::path::PathBuf {
    let base = std::env::var_os("XDG_RUNTIME_DIR")
        .map_or_else(|| std::env::temp_dir().join(format!("fili-term-{}", crate::sys::uid())), std::path::PathBuf::from);
    base.join("fili-term")
}

/// `[debug] incidents = "off"` in ~/.config/filigrane/fili-term.toml turns the incidents of a real bug off (logs.rs)
pub fn incidents_on() -> bool {
    let home = std::env::var("HOME").unwrap_or_default();
    let config = std::env::var("XDG_CONFIG_HOME").unwrap_or_else(|_| format!("{home}/.config"));
    incidents_setting(
        &std::fs::read_to_string(std::path::Path::new(&config).join("filigrane/fili-term.toml")).unwrap_or_default(),
    )
}

fn incidents_setting(text: &str) -> bool {
    let mut inside = false;
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            inside = line == "[debug]";
        } else if inside
            && let Some((key, value)) = line.split_once('=')
            && key.trim() == "incidents"
        {
            return value.split('#').next().unwrap_or("").trim().trim_matches('"') != "off";
        }
    }
    true
}

/// One field of the request line sent to the window process (tab separated, one line): tabs, newlines and
/// backslashes are escaped, so that an argument of `-e` (a multi-line script) arrives as it was given.
pub fn escape_field(text: &str) -> String {
    text.replace('\\', "\\\\").replace('\t', "\\t").replace('\n', "\\n").replace('\r', "\\r")
}

pub fn unescape_field(field: &str) -> String {
    let mut out = String::with_capacity(field.len());
    let mut chars = field.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('t') => out.push('\t'),
            Some('n') => out.push('\n'),
            Some('r') => out.push('\r'),
            Some(other) => out.push(other),
            None => out.push('\\'),
        }
    }
    out
}

pub fn daemon_socket() -> std::path::PathBuf {
    runtime_dir().join("daemon.sock")
}

#[cfg(test)]
mod tests {
    use super::{escape_field, incidents_setting, unescape_field};

    #[test]
    fn a_request_field_comes_back_as_it_was_given() {
        for text in ["", "plain", "a=1\nb=2;\r\n\tc", "printf 'x\\n' \\", "été\\t"] {
            let field = escape_field(text);
            assert!(!field.contains(['\t', '\n', '\r']), "{field:?}");
            assert_eq!(unescape_field(&field), text);
        }
    }

    #[test]
    fn incidents_are_on_unless_the_debug_section_turns_them_off() {
        assert!(incidents_setting(""));
        assert!(incidents_setting("incidents = \"off\"\n[theme]\nx = 1"));
        assert!(incidents_setting("[debug]\nother = 1"));
        assert!(!incidents_setting("font_size = 12\n[debug]\nincidents = \"off\"  # no\n"));
        assert!(incidents_setting("[debug]\nincidents = \"on\""));
    }
}
