//! Settings and usage counts, kept in %APPDATA%\EmojiPop\settings.json.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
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
    /// The user's own shortcuts, in their order. Entries that don't parse are dropped on load.
    #[serde(deserialize_with = "lenient_custom")]
    pub custom: Vec<Custom>,
    /// Offer the user's own shortcuts in skipped apps and sites.
    pub custom_in_skipped: bool,
    /// Check for updates once a day: `None` until the user has been asked.
    pub update_check: Option<bool>,
    /// Unix seconds of the last update check attempt.
    pub last_update_check: u64,
    /// Newest version the user was already notified about.
    pub notified_version: String,
    /// First aliases of built-in emoji the user hid from suggestions, sorted and unique.
    #[serde(deserialize_with = "sorted_unique")]
    pub hidden: Vec<String>,
    /// First aliases of built-in emoji suggested first: when what you type starts one of their names,
    /// they come before the other matches. Sorted and unique; never also in `hidden`.
    #[serde(deserialize_with = "sorted_unique")]
    pub preferred: Vec<String>,
    /// The character that starts (and, typed again, completes) a shortcode: one of `TRIGGERS`.
    #[serde(deserialize_with = "valid_trigger")]
    pub trigger: String,
}

/// Trigger characters offered in Settings, with their names. Never a character a name can contain.
pub const TRIGGERS: [(char, &str); 4] = [(':', "Colon"), (';', "Semicolon"), ('\\', "Backslash"), ('`', "Backtick")];

fn valid_trigger<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    let s = String::deserialize(d)?;
    let ok = s.chars().count() == 1 && TRIGGERS.iter().any(|(c, _)| s.starts_with(*c));
    Ok(if ok { s } else { ":".into() })
}

fn sorted_unique<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<String>, D::Error> {
    let mut v: Vec<String> = Vec::deserialize(d)?;
    v.sort();
    v.dedup();
    Ok(v)
}

impl Settings {
    pub fn trigger_char(&self) -> char {
        self.trigger.chars().next().filter(|c| TRIGGERS.iter().any(|(t, _)| t == c)).unwrap_or(':')
    }

    /// Hides or shows a built-in emoji by its first alias, keeping the list sorted. Hiding an emoji
    /// stops suggesting it first.
    pub fn set_hidden(&mut self, name: &str, hide: bool) {
        set_in(&mut self.hidden, name, hide);
        if hide {
            set_in(&mut self.preferred, name, false);
        }
    }

    /// Suggests a built-in emoji first, or stops, keeping the list sorted. Suggesting a hidden emoji
    /// first shows it again.
    pub fn set_preferred(&mut self, name: &str, on: bool) {
        set_in(&mut self.preferred, name, on);
        if on {
            set_in(&mut self.hidden, name, false);
        }
    }

    /// After loading a file: an emoji in both lists stays hidden.
    fn tidy(mut self) -> Self {
        let hidden = &self.hidden;
        self.preferred.retain(|p| hidden.binary_search(p).is_err());
        self
    }
}

/// Adds or removes `name` in a sorted, unique list.
fn set_in(list: &mut Vec<String>, name: &str, on: bool) {
    match (list.binary_search_by(|h| h.as_str().cmp(name)), on) {
        (Err(i), true) => list.insert(i, name.to_owned()),
        (Ok(i), false) => {
            list.remove(i);
        }
        _ => {}
    }
}

/// One of "your shortcuts": a name plus exactly one of emoji, text or image.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Custom {
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub emoji: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// File name inside the images folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image: Option<String>,
    /// Expand as soon as the name is typed as a word, without the trigger (like TextExpander).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub expand: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Content<'a> {
    Emoji(&'a str),
    Text(&'a str),
    Image(&'a str),
}

impl Custom {
    /// What it inserts, or `None` if the entry is invalid.
    pub fn content(&self) -> Option<Content<'_>> {
        if normalize_name(&self.name).as_deref() != Some(self.name.as_str()) {
            return None;
        }
        match (&self.emoji, &self.text, &self.image) {
            (Some(e), None, None) if !e.is_empty() => Some(Content::Emoji(e)),
            (None, Some(t), None) if !t.is_empty() => Some(Content::Text(t)),
            (None, None, Some(f)) if is_plain_file_name(f) => Some(Content::Image(f)),
            _ => None,
        }
    }

    pub fn usage_key(&self) -> String {
        format!("custom:{}", self.name)
    }
}

pub const MAX_NAME: usize = 40;
pub const MAX_IMAGE_BYTES: u64 = 10 * 1024 * 1024;

/// `:LoL:` -> `lol`. `None` if empty, too long or has characters a shortcode can't have.
pub fn normalize_name(raw: &str) -> Option<String> {
    let t = raw.trim();
    let t = t.trim_matches(|c| TRIGGERS.iter().any(|(t, _)| *t == c));
    let n = t.to_lowercase();
    (!n.is_empty() && n.chars().count() <= MAX_NAME && n.chars().all(crate::data::is_shortcode_char))
        .then_some(n)
}

/// Why a typed shortcode can't be saved, or `None`. `others` are the other entries' names.
pub fn name_problem(raw: &str, others: &[&str]) -> Option<String> {
    let t = raw.trim();
    if t.trim_matches(':').is_empty() {
        return Some("Enter a shortcode.".into());
    }
    let Some(n) = normalize_name(t) else {
        return Some(if t.trim_matches(':').chars().count() > MAX_NAME {
            format!("Use at most {MAX_NAME} characters.")
        } else {
            "Use only letters, digits, _ + and -.".into()
        });
    };
    others.iter().any(|o| o.eq_ignore_ascii_case(&n)).then(|| format!(":{n}: is already one of your shortcuts."))
}

fn is_plain_file_name(f: &str) -> bool {
    !f.is_empty() && !f.contains(['/', '\\', ':']) && !f.starts_with('.')
}

fn lenient_custom<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<Custom>, D::Error> {
    let raw = serde_json::Value::deserialize(d)?;
    let serde_json::Value::Array(items) = raw else { return Ok(Vec::new()) };
    Ok(items
        .into_iter()
        .filter_map(|v| serde_json::from_value::<Custom>(v).ok())
        .filter(|c| c.content().is_some())
        .collect())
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
            custom: Vec::new(),
            custom_in_skipped: true,
            update_check: None,
            last_update_check: 0,
            notified_version: String::new(),
            hidden: Vec::new(),
            preferred: Vec::new(),
            trigger: ":".into(),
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

pub fn dir() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(|d| PathBuf::from(d).join("EmojiPop"))
}

fn path() -> Option<PathBuf> {
    dir().map(|d| d.join("settings.json"))
}

pub fn images_dir() -> Option<PathBuf> {
    dir().map(|d| d.join("images"))
}

/// `PNG` -> `png`, `jpeg` -> `jpg`; `None` if not an allowed image type.
pub fn image_ext(file: &Path) -> Option<&'static str> {
    match file.extension()?.to_str()?.to_ascii_lowercase().as_str() {
        "png" => Some("png"),
        "jpg" | "jpeg" => Some("jpg"),
        "gif" => Some("gif"),
        _ => None,
    }
}

/// `<name>.<ext>`, or `<name>-2.<ext>`, `-3`... while `taken` says so.
pub fn unique_file_name(name: &str, ext: &str, taken: impl Fn(&str) -> bool) -> String {
    let mut candidate = format!("{name}.{ext}");
    let mut n = 2;
    while taken(&candidate) {
        candidate = format!("{name}-{n}.{ext}");
        n += 1;
    }
    candidate
}

/// Copies a picked image into the images folder; returns the stored file name.
pub fn import_image(src: &Path, name: &str) -> Result<String, String> {
    import_image_into(src, name, &images_dir().ok_or("No settings folder.")?)
}

pub fn import_image_into(src: &Path, name: &str, dir: &Path) -> Result<String, String> {
    let ext = image_ext(src).ok_or("Choose a PNG, JPG or GIF file.")?;
    let len = std::fs::metadata(src).map_err(|_| "That file can't be read.")?.len();
    if len > MAX_IMAGE_BYTES {
        return Err("That image is over 10 MB. Choose a smaller one.".into());
    }
    std::fs::create_dir_all(dir).map_err(|_| "The images folder can't be created.")?;
    let file = unique_file_name(name, ext, |f| dir.join(f).exists());
    std::fs::copy(src, dir.join(&file)).map_err(|_| "That file can't be copied.")?;
    Ok(file)
}

/// Deletes an image file once no entry in `custom` points to it any more.
pub fn remove_image_if_unused(file: &str, custom: &[Custom]) {
    if is_plain_file_name(file)
        && !custom.iter().any(|c| c.image.as_deref() == Some(file))
        && let Some(d) = images_dir()
    {
        let _ = std::fs::remove_file(d.join(file));
    }
}

/// Bumped on every save, so caches built from settings know when to rebuild.
pub static GENERATION: AtomicU64 = AtomicU64::new(0);

pub fn get() -> &'static Mutex<Settings> {
    static S: OnceLock<Mutex<Settings>> = OnceLock::new();
    S.get_or_init(|| {
        let loaded = path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .and_then(|s| serde_json::from_str::<Settings>(&s).ok())
            .map(Settings::tidy)
            .unwrap_or_default();
        Mutex::new(loaded)
    })
}

pub fn save() {
    GENERATION.fetch_add(1, Ordering::SeqCst);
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
        assert!(s.custom.is_empty());
        assert!(s.custom_in_skipped);
        assert_eq!(s.update_check, None);
        assert_eq!(s.last_update_check, 0);
    }

    #[test]
    fn update_fields_round_trip() {
        let s: Settings =
            serde_json::from_str(r#"{"update_check":true,"last_update_check":1766000000,"notified_version":"0.4.2"}"#)
                .unwrap();
        assert_eq!(s.update_check, Some(true));
        let back: Settings = serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
        assert_eq!((back.update_check, back.last_update_check, back.notified_version.as_str()), (Some(true), 1766000000, "0.4.2"));
        let json = serde_json::to_string(&Settings::default()).unwrap();
        assert!(json.contains(r#""update_check":null"#));
    }

    #[test]
    fn trigger_setting() {
        assert_eq!(Settings::default().trigger_char(), ':');
        let s: Settings = serde_json::from_str(r#"{"trigger":";"}"#).unwrap();
        assert_eq!(s.trigger_char(), ';');
        for bad in ["\"a\"", "\"::\"", "\"\"", "\"-\"", "5"] {
            let s: Result<Settings, _> = serde_json::from_str(&format!("{{\"trigger\":{bad}}}"));
            assert_eq!(s.map(|s| s.trigger_char()).unwrap_or(':'), ':', "{bad}");
        }
        assert_eq!(normalize_name(";lol;").as_deref(), Some("lol"));
    }

    #[test]
    fn expand_round_trip() {
        let s: Settings = serde_json::from_str(r#"{"custom":[{"name":"kkem","text":"a@b.c","expand":true},{"name":"lol","emoji":"😂"}]}"#).unwrap();
        assert!(s.custom[0].expand);
        assert!(!s.custom[1].expand);
        let json = serde_json::to_string(&s).unwrap();
        assert!(json.contains(r#""expand":true"#));
        assert_eq!(json.matches("expand").count(), 1);
    }

    #[test]
    fn hidden_list() {
        let s: Settings = serde_json::from_str(r#"{"enabled":true}"#).unwrap();
        assert!(s.hidden.is_empty());
        let mut s: Settings = serde_json::from_str(r#"{"hidden":["tada","joy","tada"]}"#).unwrap();
        assert_eq!(s.hidden, ["joy", "tada"]);
        s.set_hidden("fire", true);
        s.set_hidden("joy", true);
        s.set_hidden("tada", false);
        s.set_hidden("nope", false);
        assert_eq!(s.hidden, ["fire", "joy"]);
        let back: Settings = serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
        assert_eq!(back.hidden, ["fire", "joy"]);
    }

    #[test]
    fn preferred_list() {
        let s: Settings = serde_json::from_str(r#"{"enabled":true}"#).unwrap();
        assert!(s.preferred.is_empty());
        // Sorted, unique, and an emoji in both lists stays hidden.
        let s: Settings = serde_json::from_str::<Settings>(r#"{"preferred":["b","a","b","joy"],"hidden":["joy"]}"#).unwrap().tidy();
        assert_eq!(s.preferred, ["a", "b"]);
        assert_eq!(s.hidden, ["joy"]);
        let mut s = Settings::default();
        s.set_preferred("sweat_smile", true);
        s.set_preferred("joy", true);
        s.set_preferred("joy", true);
        assert_eq!(s.preferred, ["joy", "sweat_smile"]);
        s.set_hidden("joy", true);
        assert_eq!(s.preferred, ["sweat_smile"]);
        s.set_preferred("joy", true);
        assert!(s.hidden.is_empty());
        let back: Settings = serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
        assert_eq!(back.preferred, ["joy", "sweat_smile"]);
    }

    #[test]
    fn custom_round_trip() {
        let json = r#"{"custom":[{"name":"lol","emoji":"😂"},{"name":"shrug","text":"¯\\_(ツ)_/¯"},
            {"name":"partyparrot","image":"partyparrot.gif"}],"custom_in_skipped":false}"#;
        let s: Settings = serde_json::from_str(json).unwrap();
        assert_eq!(s.custom.len(), 3);
        assert_eq!(s.custom[0].content(), Some(Content::Emoji("😂")));
        assert_eq!(s.custom[1].content(), Some(Content::Text("¯\\_(ツ)_/¯")));
        assert_eq!(s.custom[2].content(), Some(Content::Image("partyparrot.gif")));
        assert!(!s.custom_in_skipped);
        let back: Settings = serde_json::from_str(&serde_json::to_string(&s).unwrap()).unwrap();
        assert_eq!(back.custom, s.custom);
        assert!(!serde_json::to_string(&s.custom[0]).unwrap().contains("text"));
    }

    #[test]
    fn invalid_custom_entries_are_ignored() {
        let json = r#"{"skin_tone":2,"custom":[{"name":"a","emoji":"😀","text":"x"},{"name":"b"},
            {"name":"Bad Name","emoji":"😀"},{"name":"ok","emoji":"👍"},{"name":"p","image":"../x.png"},7]}"#;
        let s: Settings = serde_json::from_str(json).unwrap();
        assert_eq!(s.skin_tone, 2);
        assert_eq!(s.custom.len(), 1);
        assert_eq!(s.custom[0].name, "ok");
        let s: Settings = serde_json::from_str(r#"{"skin_tone":4,"custom":"nope"}"#).unwrap();
        assert_eq!(s.skin_tone, 4);
        assert!(s.custom.is_empty());
    }

    #[test]
    fn names() {
        assert_eq!(normalize_name(":LoL:").as_deref(), Some("lol"));
        assert_eq!(normalize_name(" party_parrot+1 ").as_deref(), Some("party_parrot+1"));
        assert_eq!(normalize_name("two words"), None);
        assert_eq!(normalize_name("::"), None);
        assert_eq!(normalize_name(&"a".repeat(41)), None);
        assert!(normalize_name(&"a".repeat(40)).is_some());
        assert_eq!(name_problem("", &[]).as_deref(), Some("Enter a shortcode."));
        assert!(name_problem("Lol", &["lol"]).unwrap().contains("already"));
        assert!(name_problem("lol", &["shrug"]).is_none());
        assert!(name_problem("l o l", &[]).unwrap().contains("letters"));
    }

    #[test]
    fn image_files() {
        assert_eq!(image_ext(Path::new("a.JPEG")), Some("jpg"));
        assert_eq!(image_ext(Path::new("a.Gif")), Some("gif"));
        assert_eq!(image_ext(Path::new("a.webp")), None);
        let taken = ["parrot.gif", "parrot-2.gif"];
        assert_eq!(unique_file_name("parrot", "gif", |f| taken.contains(&f)), "parrot-3.gif");
        assert_eq!(unique_file_name("cat", "png", |f| taken.contains(&f)), "cat.png");

        let tmp = std::env::temp_dir().join(format!("emojipop-test-{}", std::process::id()));
        let src = tmp.join("src");
        std::fs::create_dir_all(&src).unwrap();
        std::fs::write(src.join("Pic.JPEG"), b"x").unwrap();
        let dir = tmp.join("images");
        assert_eq!(import_image_into(&src.join("Pic.JPEG"), "cat", &dir).unwrap(), "cat.jpg");
        assert_eq!(import_image_into(&src.join("Pic.JPEG"), "cat", &dir).unwrap(), "cat-2.jpg");
        std::fs::write(src.join("a.txt"), b"x").unwrap();
        assert!(import_image_into(&src.join("a.txt"), "cat", &dir).is_err());
        let _ = std::fs::remove_dir_all(&tmp);
    }
}
