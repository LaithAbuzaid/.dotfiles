use serde::Deserialize;
use std::fs;
use std::path::PathBuf;

/// Pattern matcher supporting case-insensitive exact match and `*` / `?` globs.
#[derive(Debug, Clone)]
pub enum ClassPattern {
    ExactLower(String),
    GlobLower(String),
}

impl ClassPattern {
    pub fn compile(pat: &str) -> Self {
        let lower = pat.trim().to_ascii_lowercase();
        if lower.contains('*') || lower.contains('?') {
            Self::GlobLower(lower)
        } else {
            Self::ExactLower(lower)
        }
    }

    pub fn matches(&self, class_name: &str) -> bool {
        let cand = class_name.to_ascii_lowercase();
        match self {
            Self::ExactLower(exact) => cand == *exact,
            Self::GlobLower(pat) => glob_match(pat.as_bytes(), cand.as_bytes()),
        }
    }
}

fn glob_match(pat: &[u8], text: &[u8]) -> bool {
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star_pi: Option<usize> = None;
    let mut star_ti = 0usize;

    while ti < text.len() {
        if pi < pat.len() && (pat[pi] == b'?' || pat[pi] == text[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < pat.len() && pat[pi] == b'*' {
            star_pi = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star_pi {
            pi = sp + 1;
            star_ti += 1;
            ti = star_ti;
        } else {
            return false;
        }
    }

    while pi < pat.len() && pat[pi] == b'*' {
        pi += 1;
    }

    pi == pat.len()
}

#[derive(Debug, Deserialize)]
#[serde(default)]
struct RawConfig {
    match_classes: Vec<String>,
    enter_commands: Vec<String>,
    exit_command: String,
    on_enter: String,
    on_exit: String,
}

impl Default for RawConfig {
    fn default() -> Self {
        Self {
            match_classes: vec![
                "steam_app_*".into(),
                "gamescope".into(),
                "minecraft*".into(),
                "osu!".into(),
                "eldenring.exe".into(),
                "RainbowSix.exe".into(),
            ],
            enter_commands: vec![
                "eval hl.config({ animations = { enabled = false } })".into(),
                "eval hl.config({ decoration = { shadow = { enabled = false } } })".into(),
                "eval hl.config({ decoration = { blur = { enabled = false } } })".into(),
                "eval hl.config({ general = { gaps_in = 0 } })".into(),
                "eval hl.config({ general = { gaps_out = 0 } })".into(),
                "eval hl.config({ decoration = { rounding = 0 } })".into(),
            ],
            exit_command: "reload".into(),
            on_enter: String::new(),
            on_exit: String::new(),
        }
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    pub patterns: Vec<ClassPattern>,
    pub enter_commands: Vec<String>,
    pub exit_command: String,
    pub on_enter: Option<String>,
    pub on_exit: Option<String>,
}

impl Config {
    pub fn config_path() -> PathBuf {
        let base = std::env::var_os("XDG_CONFIG_HOME")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                let home = std::env::var_os("HOME").unwrap_or_default();
                PathBuf::from(home).join(".config")
            });
        base.join("hypr-gamemode").join("config.toml")
    }

    pub fn load() -> Self {
        let path = Self::config_path();
        let raw = match fs::read_to_string(&path) {
            Ok(content) => match toml::from_str::<RawConfig>(&content) {
                Ok(parsed) => parsed,
                Err(err) => {
                    eprintln!("hypr-daemon: invalid config {}: {err}; using defaults", path.display());
                    RawConfig::default()
                }
            },
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => RawConfig::default(),
            Err(err) => {
                eprintln!("hypr-daemon: cannot read {}: {err}; using defaults", path.display());
                RawConfig::default()
            }
        };

        let patterns = raw
            .match_classes
            .into_iter()
            .filter(|s| !s.trim().is_empty())
            .map(|s| ClassPattern::compile(&s))
            .collect();

        let enter_commands = raw
            .enter_commands
            .into_iter()
            .filter(|s| !s.trim().is_empty())
            .collect();

        let exit_command = if raw.exit_command.trim().is_empty() {
            "reload".into()
        } else {
            raw.exit_command
        };

        let on_enter = (!raw.on_enter.trim().is_empty()).then_some(raw.on_enter);
        let on_exit = (!raw.on_exit.trim().is_empty()).then_some(raw.on_exit);

        Self {
            patterns,
            enter_commands,
            exit_command,
            on_enter,
            on_exit,
        }
    }

    pub fn is_game_class(&self, class_name: &str) -> bool {
        if class_name.trim().is_empty() {
            return false;
        }
        self.patterns.iter().any(|p| p.matches(class_name))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_exact_and_globs_case_insensitively() {
        let p1 = ClassPattern::compile("steam_app_*");
        let p2 = ClassPattern::compile("osu!");
        let p3 = ClassPattern::compile("Minecraft*");

        assert!(p1.matches("steam_app_1245620"));
        assert!(p1.matches("STEAM_APP_730"));
        assert!(!p1.matches("steam"));

        assert!(p2.matches("osu!"));
        assert!(p2.matches("OSU!"));
        assert!(!p2.matches("osu!lazer"));

        assert!(p3.matches("Minecraft 1.21"));
        assert!(p3.matches("minecraft"));
    }

    #[test]
    fn parses_custom_toml_with_defaults() {
        let parsed: RawConfig = toml::from_str(
            r#"
            match_classes = ["cs2"]
            exit_command = "reload config-only"
            "#,
        )
        .unwrap();
        assert_eq!(parsed.match_classes, vec!["cs2"]);
        assert_eq!(parsed.exit_command, "reload config-only");
        assert!(!parsed.enter_commands.is_empty());
    }
}
