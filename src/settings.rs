//! Settings and usage counts, kept in %APPDATA%\EmojiPop\settings.json.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

#[derive(Serialize, Deserialize, Clone)]
#[serde(default)]
pub struct Settings {
    pub enabled: bool,
    /// 0 = default yellow, 1-5 = light to dark.
    pub skin_tone: u8,
    pub welcomed: bool,
    pub usage: HashMap<String, u32>,
}

impl Default for Settings {
    fn default() -> Self {
        Self { enabled: true, skin_tone: 0, welcomed: false, usage: HashMap::new() }
    }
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
