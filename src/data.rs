//! Emoji database (GitHub's gemoji list, MIT) and shortcode search.

use serde::Deserialize;
use std::collections::HashMap;

#[derive(Deserialize)]
struct RawEmoji {
    emoji: String,
    description: String,
    aliases: Vec<String>,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    skin_tones: bool,
}

pub struct Emoji {
    pub ch: String,
    pub aliases: Vec<String>,
    pub tags: Vec<String>,
    pub words: Vec<String>,
    pub skin_tones: bool,
}

impl Emoji {
    pub fn name(&self) -> &str {
        &self.aliases[0]
    }
}

pub fn load() -> Vec<Emoji> {
    let raw: Vec<RawEmoji> =
        serde_json::from_str(include_str!("../data/emoji.json")).expect("bundled emoji.json parses");
    raw.into_iter()
        .filter(|r| !r.aliases.is_empty())
        .map(|r| Emoji {
            words: r
                .description
                .to_lowercase()
                .split(|c: char| !c.is_alphanumeric())
                .filter(|w| !w.is_empty())
                .map(str::to_owned)
                .collect(),
            ch: r.emoji,
            aliases: r.aliases,
            tags: r.tags,
            skin_tones: r.skin_tones,
        })
        .collect()
}

/// Characters that can appear in a shortcode after the opening colon.
pub fn is_shortcode_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || c == '+' || c == '-'
}

fn score(e: &Emoji, q: &str) -> i32 {
    let mut best = 0;
    for a in &e.aliases {
        let s = if a == q {
            1000
        } else if a.starts_with(q) {
            800 - (a.len() as i32 - q.len() as i32).min(100)
        } else if a.split('_').skip(1).any(|part| part.starts_with(q)) {
            600 - (a.len() as i32).min(100)
        } else if q.len() >= 3 && a.contains(q) {
            200
        } else {
            0
        };
        best = best.max(s);
    }
    if best < 500 {
        for t in &e.tags {
            if t == q {
                best = best.max(500);
            } else if t.starts_with(q) {
                best = best.max(400);
            }
        }
    }
    if best < 300 && e.words.iter().any(|w| w.starts_with(q)) {
        best = 300;
    }
    best
}

/// Best matches for `query`, most relevant first. `usage` boosts emoji the user picks often.
pub fn search(db: &[Emoji], query: &str, usage: &HashMap<String, u32>, limit: usize) -> Vec<usize> {
    if query.is_empty() {
        return Vec::new();
    }
    let mut hits: Vec<(i32, usize)> = db
        .iter()
        .enumerate()
        .filter_map(|(i, e)| {
            let s = score(e, query);
            (s > 0).then(|| {
                let used = usage.get(e.name()).copied().unwrap_or(0).min(40) as i32;
                (s + used * 8, i)
            })
        })
        .collect();
    hits.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
    hits.into_iter().take(limit).map(|(_, i)| i).collect()
}

/// The emoji whose shortcode is exactly `query`, for `:fire:`-style completion.
pub fn exact(db: &[Emoji], query: &str) -> Option<usize> {
    db.iter().position(|e| e.aliases.iter().any(|a| a == query))
}

/// Applies a Fitzpatrick skin tone (1-5) to an emoji that supports one.
pub fn with_skin_tone(e: &Emoji, tone: u8) -> String {
    if tone == 0 || tone > 5 || !e.skin_tones {
        return e.ch.clone();
    }
    let modifier = char::from_u32(0x1F3FA + tone as u32).unwrap();
    let mut chars = e.ch.chars();
    let mut out = String::new();
    if let Some(first) = chars.next() {
        out.push(first);
        out.push(modifier);
    }
    let rest: String = chars.collect();
    out.push_str(rest.strip_prefix('\u{FE0F}').unwrap_or(&rest));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn top(db: &[Emoji], q: &str) -> String {
        let hits = search(db, q, &HashMap::new(), 6);
        db[hits[0]].name().to_owned()
    }

    #[test]
    fn ranking() {
        let db = load();
        assert!(db.len() > 1800);
        assert_eq!(top(&db, "fire"), "fire");
        assert_eq!(top(&db, "thumbsup"), "+1");
        assert_eq!(top(&db, "+1"), "+1");
        assert_eq!(top(&db, "joy"), "joy");
        assert_eq!(top(&db, "tada"), "tada");
        assert_eq!(top(&db, "heart"), "heart");
        assert!(search(&db, "zzzzqq", &HashMap::new(), 6).is_empty());
    }

    #[test]
    fn usage_boost() {
        let db = load();
        let mut usage = HashMap::new();
        usage.insert("smiling_face_with_three_hearts".to_owned(), 40);
        assert_eq!(db[search(&db, "smi", &usage, 6)[0]].name(), "smiling_face_with_three_hearts");
    }

    #[test]
    fn exact_match() {
        let db = load();
        assert_eq!(db[exact(&db, "fire").unwrap()].ch, "🔥");
        assert!(exact(&db, "fir").is_none());
    }

    #[test]
    fn skin_tones() {
        let db = load();
        let get = |n: &str| &db[exact(&db, n).unwrap()];
        assert_eq!(with_skin_tone(get("+1"), 3), "👍🏽");
        assert_eq!(with_skin_tone(get("point_up"), 1), "☝🏻");
        assert_eq!(with_skin_tone(get("technologist"), 5), "🧑🏿\u{200D}💻");
        assert_eq!(with_skin_tone(get("fire"), 3), "🔥");
        assert_eq!(with_skin_tone(get("+1"), 0), "👍");
    }
}
