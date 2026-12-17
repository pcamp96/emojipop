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

/// How well one shortcode name matches the query: exact, prefix, word after a separator, contains.
/// Built-in aliases split words on `_`; the user's own names also on `-`.
fn alias_score(a: &str, q: &str, seps: &[char]) -> i32 {
    if a == q {
        1000
    } else if a.starts_with(q) {
        800 - (a.len() as i32 - q.len() as i32).min(100)
    } else if a.split(seps).skip(1).any(|part| part.starts_with(q)) {
        600 - (a.len() as i32).min(100)
    } else if q.len() >= 3 && a.contains(q) {
        200
    } else {
        0
    }
}

fn score(e: &Emoji, q: &str) -> i32 {
    let mut best = 0;
    for a in &e.aliases {
        best = best.max(alias_score(a, q, &['_']));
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

/// The user's own shortcuts matching `query`, best first; ties keep the user's order.
pub fn search_custom(
    custom: &[crate::settings::Custom],
    query: &str,
    usage: &HashMap<String, u32>,
    limit: usize,
) -> Vec<usize> {
    if query.is_empty() {
        return Vec::new();
    }
    let mut hits: Vec<(i32, usize)> = custom
        .iter()
        .enumerate()
        .filter_map(|(i, c)| {
            let s = alias_score(&c.name, query, &['_', '-']);
            (s > 0).then(|| {
                let used = usage.get(&c.usage_key()).copied().unwrap_or(0).min(40) as i32;
                (s + used * 8, i)
            })
        })
        .collect();
    hits.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
    hits.into_iter().take(limit).map(|(_, i)| i).collect()
}

/// What the Emoji field of the Add/Edit dialog holds: an emoji, or a shortcode (`joy`, `:joy:`)
/// that is resolved to its emoji.
#[derive(Debug, PartialEq)]
pub enum Resolved {
    Emoji(String),
    UnknownName(String),
    Invalid,
    Empty,
}

pub fn resolve_emoji(db: &[Emoji], input: &str) -> Resolved {
    let t = input.trim();
    if t.is_empty() {
        return Resolved::Empty;
    }
    if t.chars().all(|c| is_shortcode_char(c) || c == ':') {
        let Some(n) = crate::settings::normalize_name(t) else { return Resolved::Invalid };
        return match exact(db, &n) {
            Some(i) => Resolved::Emoji(db[i].ch.clone()),
            None => Resolved::UnknownName(n),
        };
    }
    // Anything else must look like emoji only: no letters or spaces, at least one symbol from
    // the emoji ranges (keycaps like 1️⃣ carry an ASCII digit, so digits and # * are allowed).
    let no_text = t.chars().all(|c| {
        !c.is_whitespace() && !c.is_alphabetic() && (!c.is_ascii() || c.is_ascii_digit() || c == '#' || c == '*')
    });
    let has_symbol = t.chars().any(|c| c as u32 >= 0x2000 || matches!(c as u32, 0xA9 | 0xAE));
    if no_text && has_symbol { Resolved::Emoji(t.to_owned()) } else { Resolved::Invalid }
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
    fn emoji_field_resolution() {
        let db = load();
        let joy = Resolved::Emoji("😂".into());
        assert_eq!(resolve_emoji(&db, "joy"), joy);
        assert_eq!(resolve_emoji(&db, " :joy: "), joy);
        assert_eq!(resolve_emoji(&db, "😂"), joy);
        assert_eq!(resolve_emoji(&db, "👍🏽"), Resolved::Emoji("👍🏽".into()));
        assert_eq!(resolve_emoji(&db, "1\u{FE0F}\u{20E3}"), Resolved::Emoji("1\u{FE0F}\u{20E3}".into()));
        assert_eq!(resolve_emoji(&db, "nosuchname"), Resolved::UnknownName("nosuchname".into()));
        assert_eq!(resolve_emoji(&db, "hi 😂"), Resolved::Invalid);
        assert_eq!(resolve_emoji(&db, "日本"), Resolved::Invalid);
        assert_eq!(resolve_emoji(&db, "  "), Resolved::Empty);
    }

    #[test]
    fn custom_search() {
        use crate::settings::Custom;
        let c = |n: &str| Custom { name: n.into(), emoji: Some("😀".into()), ..Default::default() };
        let custom = vec![c("lol"), c("lolcat"), c("big-lol"), c("shrug")];
        let mut usage = HashMap::new();
        assert_eq!(search_custom(&custom, "lol", &usage, 7), vec![0, 1, 2]);
        assert!(search_custom(&custom, "zz", &usage, 7).is_empty());
        usage.insert("custom:lolcat".to_owned(), 40);
        assert_eq!(search_custom(&custom, "lol", &usage, 7)[0], 1);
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
