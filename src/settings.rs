//! Settings and usage counts, kept in %APPDATA%\EmojiPop\settings.json.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

/// Apps and sites with their own `:emoji:` picker, where EmojiPop stays out of the way.
pub const DEFAULT_EXCLUDED: &[&str] =
    &["slack.exe", "discord.exe", "slack.com", "discord.com", "x.com", "twitter.com"];

#[derive(Serialize, Deserialize, Clone)]
#[serde(default)]
pub struct Settings {
    pub enabled: bool,
    /// 0 = default yellow, 1-5 = light to dark.
    pub skin_tone: u8,
    /// Letters typed after the colon before suggestions appear (1-3).
    pub min_chars: u8,
    /// Process names (`slack.exe`) and website domains (`x.com`).
    pub excluded: Vec<String>,
    pub welcomed: bool,
    pub usage: HashMap<String, u32>,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            enabled: true,
            skin_tone: 0,
            min_chars: 2,
            excluded: DEFAULT_EXCLUDED.iter().map(|s| s.to_string()).collect(),
            welcomed: false,
            usage: HashMap::new(),
        }
    }
}

/// What an exclusion entry refers to, normalized.
#[derive(Debug, PartialEq)]
pub enum Rule {
    Process(String),
    Site(String),
}

/// Parses what the user typed: `Slack`, `slack.exe`, `x.com`, `https://www.x.com/home`.
pub fn parse_rule(entry: &str) -> Option<Rule> {
    let e = entry.trim().to_lowercase();
    if e.is_empty() || e.contains(char::is_whitespace) {
        return None;
    }
    if e.ends_with(".exe") {
        return Some(Rule::Process(e));
    }
    let host = host_of(&e)?;
    if host.contains('.') { Some(Rule::Site(host)) } else { Some(Rule::Process(format!("{host}.exe"))) }
}

/// Host part of a URL or address-bar text, without `www.`.
pub fn host_of(url: &str) -> Option<String> {
    let s = url.trim().to_lowercase();
    let s = s.split_once("://").map(|(_, rest)| rest).unwrap_or(&s);
    let host = s.split(['/', '?', '#']).next()?.rsplit('@').next()?;
    let host = host.split(':').next()?;
    let host = host.strip_prefix("www.").unwrap_or(host);
    (!host.is_empty() && !host.contains(char::is_whitespace)).then(|| host.to_owned())
}

pub fn site_matches(host: &str, rule_host: &str) -> bool {
    host == rule_host || host.ends_with(&format!(".{rule_host}"))
}

fn path() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(|d| PathBuf::from(d).join("EmojiPop").join("settings.json"))
}

pub fn get() -> &'static Mutex<Settings> {
    static S: OnceLock<Mutex<Settings>> = OnceLock::new();
    S.get_or_init(|| {
        let loaded = path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        Mutex::new(loaded)
    })
}

pub fn save() {
    let snapshot = get().lock().unwrap().clone();
    if let Some(p) = path() {
        if let Some(dir) = p.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let tmp = p.with_extension("json.tmp");
        if let Ok(json) = serde_json::to_string_pretty(&snapshot) {
            if std::fs::write(&tmp, json).is_ok() {
                let _ = std::fs::rename(&tmp, &p);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rules() {
        assert_eq!(parse_rule("Slack.exe"), Some(Rule::Process("slack.exe".into())));
        assert_eq!(parse_rule("discord"), Some(Rule::Process("discord.exe".into())));
        assert_eq!(parse_rule("x.com"), Some(Rule::Site("x.com".into())));
        assert_eq!(parse_rule("https://www.X.com/home?x=1"), Some(Rule::Site("x.com".into())));
        assert_eq!(parse_rule("  "), None);
        assert_eq!(parse_rule("two words"), None);
    }

    #[test]
    fn hosts() {
        assert_eq!(host_of("x.com/home").as_deref(), Some("x.com"));
        assert_eq!(host_of("https://app.slack.com/client/T1").as_deref(), Some("app.slack.com"));
        assert_eq!(host_of("localhost:3000/x").as_deref(), Some("localhost"));
        assert!(site_matches("app.slack.com", "slack.com"));
        assert!(site_matches("x.com", "x.com"));
        assert!(!site_matches("notx.com", "x.com"));
    }

    #[test]
    fn old_settings_files_get_default_exclusions() {
        let s: Settings = serde_json::from_str(r#"{"enabled":true,"skin_tone":3,"usage":{"fire":2}}"#).unwrap();
        assert_eq!(s.skin_tone, 3);
        assert_eq!(s.min_chars, 2);
        assert!(s.excluded.iter().any(|e| e == "x.com"));
    }
}
