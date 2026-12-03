// Theme and window settings of the window. The theme is read by the kit (fili_ui::theme): ~/.config/filigrane/fili-term.toml over the
// shared theme.toml over the theme in use ([theme] base) over the reference.
use fili_ui::theme as kit;
pub use fili_ui::theme::{Val, parse_sections};
use std::{path::PathBuf};

const APP: &str = "fili-term";

fn config_dir() -> PathBuf {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config"));
    base.join("filigrane")
}

pub fn path() -> PathBuf {
    config_dir().join("fili-term.toml")
}

/// A part of the window ("header", "footer"): the `--key` / `--no-key` flag, then `[window] key` of fili-term.toml, then of
/// theme.toml (written by `fili-theme header|footer on|off`); shown when none says otherwise
pub fn window_layers(key: &str, global: &str, user: &str, args: &[String]) -> bool {
    // --sober: a window that only runs a command (news, updates...) has neither header nor footer, unless a flag says so
    let flags = [format!("--{key}"), format!("--no-{key}")];
    if key != "attention" && is_sober(args) && !args.iter().any(|a| flags.contains(a)) {
        return false;
    }
    kit::window_layers(key, global, user, args)
}

/// Whether the window is sober (`--sober`): no header, footer, sidebar or command journal, for a window that only runs one command
pub fn is_sober(args: &[String]) -> bool {
    args.iter().any(|a| a == "--sober")
}

pub fn global_path() -> PathBuf {
    kit::global_path()
}

// The kit's theme, with the palette of the mode where the window reads it (`FiliTheme.m.palette`)
pub fn theme_json() -> String {
    let layers = kit::Layers::load(Some(APP));
    let mut json = layers.json();
    for mode in ["dark", "light"] {
        if let Some(kit::Val::List(palette)) = layers.terminal(mode).get("palette") {
            let colours: Vec<String> = palette.iter().map(|c| kit::json_str(c)).collect();
            let head = format!("\"{mode}\":{{");
            json = json.replacen(&head, &format!("{head}\"palette\":[{}],", colours.join(",")), 1);
        }
    }
    json
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_parts_flag_then_app_then_global() {
        let none: Vec<String> = vec![];
        assert!(window_layers("header", "", "", &none));
        assert!(!window_layers("header", "[window]\nheader = false\n", "", &none));
        assert!(window_layers("header", "[window]\nheader = false\n", "[window]\nheader = true\n", &none));
        assert!(window_layers("header", "[window]\nheader = false\n", "", &["--header".to_string()]));
        assert!(!window_layers("footer", "", "", &["--no-footer".to_string()]));
        let sober = ["--sober".to_string()];
        assert!(!window_layers("header", "", "", &sober) && !window_layers("footer", "", "", &sober));
        assert!(window_layers("header", "", "", &["--sober".to_string(), "--header".to_string()]));
        assert!(window_layers("attention", "", "", &sober));
        assert!(window_layers("footer", "[window]\nheader = false\n", "", &none));
    }

    #[test]
    fn each_mode_carries_the_terminal_palette() {
        let json = theme_json();
        assert!(json.starts_with("{\"dark\":{\"palette\":["), "{json}");
        assert!(json.contains("\"light\":{\"palette\":["), "{json}");
    }
}
