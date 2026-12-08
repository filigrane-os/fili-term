//! Agent conversations brought back with a restored layout. Claude Code writes `sessions/<pid>.json` in its folder while
//! it runs: the window keeps the line that resumes the conversation of each pane, and types it at the first prompt of the
//! new shell when the pane's old session is gone (`resume_agents` in fili-term.toml).
use std::{collections::HashSet, path::Path, path::PathBuf, sync::Mutex};

/// Options of the first launch that the resumed one keeps: alone, and followed by a value
const FLAGS: &[&str] = &["--dangerously-skip-permissions"];
const VALUED: &[&str] = &["--permission-mode", "--model"];

/// Conversations already resumed by this process: two panes never write the same one
static CLAIMED: Mutex<Option<HashSet<String>>> = Mutex::new(None);

fn claude_dir() -> PathBuf {
    std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| Path::new(&std::env::var_os("HOME").unwrap_or_default()).join(".claude"))
}

fn is_id(s: &str) -> bool {
    s.len() == 36 && s.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

fn is_value(s: &str) -> bool {
    !s.is_empty() && !s.starts_with('-') && s.chars().all(|c| c.is_ascii_alphanumeric() || "._-[]".contains(c))
}

/// The value of `"sessionId"` in a session file
fn session_id(json: &str) -> Option<&str> {
    let rest = json.split_once("\"sessionId\"")?.1.trim_start().strip_prefix(':')?.trim_start().strip_prefix('"')?;
    rest.split_once('"').map(|(id, _)| id).filter(|id| is_id(id))
}

fn line_for(id: &str, argv: &[String]) -> String {
    let mut line = format!("claude --resume {id}");
    let mut words = argv.iter();
    while let Some(w) = words.next() {
        if FLAGS.contains(&w.as_str()) {
            line = format!("{line} {w}");
        } else if VALUED.contains(&w.as_str()) {
            if let Some(v) = words.next().filter(|v| is_value(v)) {
                line = format!("{line} {w} {v}");
            }
        } else if let Some((flag, v)) = w.split_once('=') {
            if VALUED.contains(&flag) && is_value(v) {
                line = format!("{line} {flag} {v}");
            }
        }
    }
    line
}

/// The line that resumes the conversation of the Claude Code running as `pid`
pub fn line_of(pid: u32) -> Option<String> {
    let json = std::fs::read_to_string(claude_dir().join(format!("sessions/{pid}.json"))).ok()?;
    let argv: Vec<String> = std::fs::read(format!("/proc/{pid}/cmdline"))
        .map(|b| b.split(|c| *c == 0).map(|w| String::from_utf8_lossy(w).into_owned()).collect())
        .unwrap_or_default();
    Some(line_for(session_id(&json)?, &argv))
}

/// The conversation of a saved line, when the line is one that `line_of` writes and nothing else
fn checked(line: &str) -> Option<&str> {
    let words: Vec<String> = line.split(' ').map(str::to_string).collect();
    let id = line.strip_prefix("claude --resume ")?.split(' ').next().filter(|id| is_id(id))?;
    (line_for(id, &words[3..]) == line).then_some(id)
}

/// Claude Code keeps a transcript from the first message on; a conversation without one cannot be resumed
fn has_transcript(dir: &Path, id: &str) -> bool {
    let file = format!("{id}.jsonl");
    std::fs::read_dir(dir.join("projects")).into_iter().flatten().flatten().any(|p| p.path().join(&file).is_file())
}

/// What to type for a saved line: None when it is not one of ours, has nothing to resume or was already resumed
pub fn claim(line: &str) -> Option<String> {
    let id = checked(line)?;
    if !has_transcript(&claude_dir(), id) {
        return None;
    }
    CLAIMED.lock().unwrap().get_or_insert_default().insert(id.to_string()).then(|| format!("{line}\r"))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "57e12b8e-bbd7-4d8f-9da0-e84d05f9297a";

    fn words(s: &str) -> Vec<String> {
        s.split(' ').map(str::to_string).collect()
    }

    #[test]
    fn the_id_of_a_session_file() {
        assert_eq!(session_id(&format!("{{\"pid\":1,\"sessionId\":\"{ID}\",\"cwd\":\"/x\"}}")), Some(ID));
        assert_eq!(session_id("{\"sessionId\":\"x; rm -rf /\"}"), None);
    }

    #[test]
    fn a_resume_keeps_the_options_that_matter() {
        let argv = words("claude --dangerously-skip-permissions --resume old --model=opus --permission-mode plan hello");
        assert_eq!(
            line_for(ID, &argv),
            format!("claude --resume {ID} --dangerously-skip-permissions --model opus --permission-mode plan")
        );
    }

    #[test]
    fn only_our_own_lines_are_typed() {
        let line = format!("claude --resume {ID} --model opus");
        assert_eq!(checked(&line), Some(ID));
        assert_eq!(checked(&format!("claude --resume {ID}; rm -rf ~")), None);
        assert_eq!(checked(&format!("claude --resume {ID} && true")), None);
        assert_eq!(checked("rm -rf ~"), None);
    }
}
