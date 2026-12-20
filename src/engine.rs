//! The typing state machine: watches keys after a `:` and decides when to show
//! suggestions, which keys to swallow, and what to replace. No Win32 in here.

use crate::data::{self, Emoji};
use crate::settings::{Content, Custom};
use std::collections::HashMap;

/// Default shortcode characters typed before the popup appears (`:` + 2).
pub const MIN_QUERY: usize = 2;
pub const MAX_QUERY: usize = 40;
pub const MAX_ROWS: usize = 7;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Key {
    Char(char),
    Backspace,
    Up,
    Down,
    /// Tab or Enter.
    Accept,
    Escape,
    /// Arrows left/right, Home, Delete, F-keys...: the caret may have moved.
    Other,
    /// Ctrl/Alt/Win combinations.
    Shortcut,
}

#[derive(Debug, PartialEq)]
pub enum Verdict {
    Pass,
    Swallow,
}

/// Longest text snippet that is typed as key events; longer ones are pasted.
pub const MAX_TYPED_TEXT: usize = 200;

/// One popup row: a built-in emoji (index into the db) or one of the user's shortcuts.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Hit {
    Emoji(usize),
    Custom(usize),
}

#[derive(Debug, Clone, PartialEq)]
pub enum Insert {
    /// Typed as Unicode key events.
    Type(String),
    /// Text put on the clipboard and pasted.
    Paste(String),
    /// An image file name in the images folder, pasted.
    Image(String),
}

impl Insert {
    /// A snippet is typed when it's one short line, pasted otherwise.
    pub fn text(t: &str) -> Insert {
        if t.contains(['\n', '\r']) || t.chars().count() > MAX_TYPED_TEXT {
            Insert::Paste(t.to_owned())
        } else {
            Insert::Type(t.to_owned())
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Commit {
    /// Characters to delete before inserting: the colon and the query.
    pub backspaces: usize,
    pub insert: Insert,
    /// Key for the usage count: the emoji's name or `custom:<name>`.
    pub name: String,
}

#[derive(Default)]
pub struct Engine {
    active: bool,
    query: String,
    prev_word_char: bool,
    dismissed: bool,
    pub matches: Vec<Hit>,
    pub sel: usize,
    /// Characters before suggestions show; 0 means MIN_QUERY.
    min_query: usize,
    /// Increments for every new `:` so the UI knows when to find the caret again.
    pub token: u64,
    /// The word being typed outside a token, for text expansion.
    word: String,
    /// The current word didn't start at a word boundary (`skkem`), so it can't expand.
    word_blocked: bool,
}

pub struct Ctx<'a> {
    pub db: &'a [Emoji],
    pub usage: &'a HashMap<String, u32>,
    pub skin_tone: u8,
    pub min_query: usize,
    /// The user's valid shortcuts (image entries only when their file exists).
    pub custom: &'a [Custom],
    /// False in skipped apps: only the user's shortcuts are offered.
    pub builtin: bool,
    /// First aliases of the emoji the user hid, sorted.
    pub hidden: &'a [String],
    /// First aliases of the emoji suggested first, sorted.
    pub preferred: &'a [String],
    /// The character that starts and completes a shortcode (`:` by default).
    pub trigger: char,
}

impl Engine {
    fn min(&self) -> usize {
        if self.min_query == 0 { MIN_QUERY } else { self.min_query }
    }

    pub fn visible(&self) -> bool {
        self.active && !self.dismissed && self.query.len() >= self.min() && !self.matches.is_empty()
    }

    pub fn query(&self) -> &str {
        &self.query
    }

    /// Forget the current token, e.g. after a click or a window switch.
    pub fn reset(&mut self) {
        self.active = false;
        self.query.clear();
        self.dismissed = false;
        self.matches.clear();
        self.sel = 0;
        self.prev_word_char = false;
    }

    fn refresh(&mut self, ctx: &Ctx) {
        self.matches.clear();
        if self.query.len() >= self.min() {
            let custom = data::search_custom(ctx.custom, &self.query, ctx.usage, MAX_ROWS);
            self.matches.extend(custom.into_iter().map(Hit::Custom));
            if ctx.builtin && self.matches.len() < MAX_ROWS {
                let rest = data::search(ctx.db, &self.query, ctx.usage, ctx.hidden, ctx.preferred, MAX_ROWS - self.matches.len());
                self.matches.extend(rest.into_iter().map(Hit::Emoji));
            }
        }
        self.sel = 0;
    }

    fn new_word(&mut self) {
        self.word.clear();
        self.word_blocked = false;
    }

    /// A word char typed outside a token: expands one of the user's shortcuts marked `expand` when
    /// the word now equals its name.
    fn expand(&mut self, c: char, ctx: &Ctx) -> Option<Commit> {
        if self.word_blocked {
            return None;
        }
        self.word.push(c.to_ascii_lowercase());
        if self.word.chars().count() > crate::settings::MAX_NAME {
            self.word_blocked = true;
            return None;
        }
        let i = ctx.custom.iter().position(|x| x.expand && x.name == self.word)?;
        let typed = self.word.chars().count() - 1;
        let mut c = self.commit(Hit::Custom(i), ctx);
        c.backspaces = typed;
        self.new_word();
        Some(c)
    }

    fn commit(&mut self, hit: Hit, ctx: &Ctx) -> Commit {
        let (insert, name) = match hit {
            Hit::Emoji(i) => {
                let e = &ctx.db[i];
                (Insert::Type(data::with_skin_tone(e, ctx.skin_tone)), e.name().to_owned())
            }
            Hit::Custom(i) => {
                let c = &ctx.custom[i];
                let insert = match c.content() {
                    Some(Content::Emoji(e)) => Insert::Type(e.to_owned()),
                    Some(Content::Text(t)) => Insert::text(t),
                    Some(Content::Image(f)) => Insert::Image(f.to_owned()),
                    None => Insert::Type(String::new()),
                };
                (insert, c.usage_key())
            }
        };
        let c = Commit { backspaces: self.query.chars().count() + 1, insert, name };
        self.reset();
        self.new_word();
        c
    }

    /// Commit the row at `row`, as when it's clicked.
    pub fn pick(&mut self, row: usize, ctx: &Ctx) -> Option<Commit> {
        if !self.visible() {
            return None;
        }
        let hit = *self.matches.get(row)?;
        Some(self.commit(hit, ctx))
    }

    pub fn key(&mut self, key: Key, ctx: &Ctx) -> (Verdict, Option<Commit>) {
        use Verdict::*;
        self.min_query = ctx.min_query;
        if self.visible() {
            match key {
                Key::Up => {
                    self.sel = (self.sel + self.matches.len() - 1) % self.matches.len();
                    return (Swallow, None);
                }
                Key::Down => {
                    self.sel = (self.sel + 1) % self.matches.len();
                    return (Swallow, None);
                }
                Key::Accept => {
                    let hit = self.matches[self.sel];
                    return (Swallow, Some(self.commit(hit, ctx)));
                }
                Key::Escape => {
                    self.dismissed = true;
                    return (Swallow, None);
                }
                _ => {}
            }
        }
        match key {
            Key::Char(t) if t == ctx.trigger => {
                if self.active && !self.query.is_empty() {
                    let hit = match ctx.custom.iter().position(|c| c.name == self.query) {
                        Some(i) => Some(Hit::Custom(i)),
                        None if ctx.builtin => data::exact_visible(ctx.db, &self.query, ctx.hidden).map(Hit::Emoji),
                        None => None,
                    };
                    if let Some(hit) = hit {
                        return (Swallow, Some(self.commit(hit, ctx)));
                    }
                    // "12:30:45" or a word that isn't a shortcode: don't start a new token.
                    self.reset();
                    self.prev_word_char = true;
                    self.word_blocked = true;
                } else if !self.prev_word_char {
                    self.word.clear();
                    self.word_blocked = true;
                    self.active = true;
                    self.query.clear();
                    self.dismissed = false;
                    self.matches.clear();
                    self.token += 1;
                }
            }
            Key::Char(c) if self.active && data::is_shortcode_char(c) => {
                self.query.push(c.to_ascii_lowercase());
                if self.query.len() > MAX_QUERY {
                    self.reset();
                } else {
                    self.refresh(ctx);
                }
            }
            Key::Char(c) => {
                self.reset();
                self.prev_word_char = c.is_alphanumeric();
                if data::is_shortcode_char(c) {
                    if let Some(commit) = self.expand(c, ctx) {
                        return (Swallow, Some(commit));
                    }
                } else {
                    self.new_word();
                }
            }
            Key::Backspace => {
                if self.active {
                    if self.query.pop().is_none() {
                        self.reset();
                    } else {
                        self.refresh(ctx);
                    }
                } else {
                    self.prev_word_char = false;
                    if self.word.pop().is_none() {
                        self.word_blocked = true;
                    }
                }
            }
            _ => {
                self.reset();
                self.new_word();
            }
        }
        (Pass, None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::OnceLock;

    fn db() -> &'static [Emoji] {
        static DB: OnceLock<Vec<Emoji>> = OnceLock::new();
        DB.get_or_init(data::load)
    }

    fn ctx(usage: &HashMap<String, u32>) -> Ctx<'_> {
        Ctx { db: db(), usage, skin_tone: 0, min_query: 2, custom: &[], builtin: true, hidden: &[], preferred: &[], trigger: ':' }
    }

    fn typ(e: &mut Engine, s: &str) -> Option<Commit> {
        let usage = HashMap::new();
        typ_ctx(e, s, &ctx(&usage))
    }

    fn typ_ctx(e: &mut Engine, s: &str, ctx: &Ctx) -> Option<Commit> {
        let mut last = None;
        for c in s.chars() {
            let (_, commit) = e.key(Key::Char(c), ctx);
            if commit.is_some() {
                last = commit;
            }
        }
        last
    }

    fn press(e: &mut Engine, k: Key) -> (Verdict, Option<Commit>) {
        let usage = HashMap::new();
        e.key(k, &ctx(&usage))
    }

    #[test]
    fn popup_after_two_chars() {
        let mut e = Engine::default();
        typ(&mut e, "hi :f");
        assert!(!e.visible());
        typ(&mut e, "i");
        assert!(e.visible());
        assert_eq!(e.query(), "fi");
    }

    #[test]
    fn enter_commits_selection() {
        let mut e = Engine::default();
        typ(&mut e, ":fire");
        let (v, c) = press(&mut e, Key::Accept);
        assert_eq!(v, Verdict::Swallow);
        let c = c.unwrap();
        assert_eq!(c.insert, Insert::Type("🔥".into()));
        assert_eq!(c.backspaces, 5);
        assert!(!e.visible());
    }

    #[test]
    fn arrows_move_selection() {
        let mut e = Engine::default();
        typ(&mut e, ":heart");
        let first = e.matches[0];
        assert_eq!(press(&mut e, Key::Down).0, Verdict::Swallow);
        assert_eq!(e.sel, 1);
        press(&mut e, Key::Up);
        press(&mut e, Key::Up);
        assert_eq!(e.sel, e.matches.len() - 1);
        assert_ne!(e.matches[e.sel], first);
    }

    #[test]
    fn closing_colon_completes_exact() {
        let mut e = Engine::default();
        let c = typ(&mut e, "nice :tada:").unwrap();
        assert_eq!(c.insert, Insert::Type("🎉".into()));
        assert_eq!(c.backspaces, 5);
    }

    #[test]
    fn ignores_colons_inside_words_and_times() {
        let mut e = Engine::default();
        typ(&mut e, "http://example");
        assert!(!e.visible());
        typ(&mut e, " 12:30");
        assert!(!e.visible());
        assert!(typ(&mut e, " a:fire:").is_none());
    }

    #[test]
    fn enter_passes_when_hidden() {
        let mut e = Engine::default();
        typ(&mut e, ":p");
        assert_eq!(press(&mut e, Key::Accept).0, Verdict::Pass);
    }

    #[test]
    fn escape_dismisses_until_next_colon() {
        let mut e = Engine::default();
        typ(&mut e, ":smi");
        assert_eq!(press(&mut e, Key::Escape).0, Verdict::Swallow);
        assert!(!e.visible());
        typ(&mut e, "le");
        assert!(!e.visible());
        assert_eq!(press(&mut e, Key::Accept).0, Verdict::Pass);
        typ(&mut e, " :smi");
        assert!(e.visible());
    }

    #[test]
    fn backspace_edits_and_cancels() {
        let mut e = Engine::default();
        typ(&mut e, ":fir");
        press(&mut e, Key::Backspace);
        assert_eq!(e.query(), "fi");
        press(&mut e, Key::Backspace);
        press(&mut e, Key::Backspace);
        assert!(!e.visible());
        press(&mut e, Key::Backspace); // deletes the colon
        typ(&mut e, "ab");
        assert!(!e.visible());
    }

    #[test]
    fn caret_moves_cancel() {
        let mut e = Engine::default();
        typ(&mut e, ":fire");
        press(&mut e, Key::Other);
        assert!(!e.visible());
        assert_eq!(press(&mut e, Key::Accept).0, Verdict::Pass);
    }

    #[test]
    fn min_query_setting() {
        let mut e = Engine::default();
        let usage = HashMap::new();
        let ctx = Ctx { min_query: 1, ..ctx(&usage) };
        e.key(Key::Char(':'), &ctx);
        e.key(Key::Char('f'), &ctx);
        assert!(e.visible());
        let ctx3 = Ctx { min_query: 3, ..ctx };
        e.key(Key::Char('i'), &ctx3);
        assert!(!e.visible());
        e.key(Key::Char('r'), &ctx3);
        assert!(e.visible());
    }

    #[test]
    fn click_picks_row() {
        let mut e = Engine::default();
        typ(&mut e, ":thumbs");
        let usage = HashMap::new();
        let ctx = Ctx { skin_tone: 2, ..ctx(&usage) };
        let c = e.pick(0, &ctx).unwrap();
        assert_eq!(c.insert, Insert::Type("👍🏼".into()));
        assert_eq!(c.backspaces, 7);
    }

    fn mine() -> Vec<Custom> {
        vec![
            Custom { name: "lol".into(), emoji: Some("😂".into()), ..Default::default() },
            Custom { name: "shrug".into(), text: Some(r"¯\_(ツ)_/¯".into()), ..Default::default() },
            Custom { name: "sig".into(), text: Some("Thanks,\nPat".into()), ..Default::default() },
            Custom { name: "partyparrot".into(), image: Some("partyparrot.gif".into()), ..Default::default() },
            Custom { name: "fire".into(), emoji: Some("🚒".into()), ..Default::default() },
        ]
    }

    #[test]
    fn custom_ranks_above_builtin() {
        let usage = HashMap::new();
        let custom = mine();
        let ctx = Ctx { custom: &custom, ..ctx(&usage) };
        let mut e = Engine::default();
        typ_ctx(&mut e, ":lo", &ctx);
        assert_eq!(e.matches[0], Hit::Custom(0));
        assert!(e.matches[1..].iter().all(|h| matches!(h, Hit::Emoji(_))));
        assert!(e.matches.len() <= MAX_ROWS);
        let (_, c) = e.key(Key::Accept, &ctx);
        let c = c.unwrap();
        assert_eq!(c.insert, Insert::Type("😂".into()));
        assert_eq!(c.name, "custom:lol");
        assert_eq!(c.backspaces, 3);
    }

    #[test]
    fn other_trigger() {
        let usage = HashMap::new();
        let ctx = Ctx { trigger: ';', ..ctx(&usage) };
        let mut e = Engine::default();
        typ_ctx(&mut e, ";fir", &ctx);
        assert!(e.visible());
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, "ok ;tada;", &ctx).unwrap().insert, Insert::Type("🎉".into()));
        let mut e = Engine::default();
        typ_ctx(&mut e, ":fir", &ctx);
        assert!(!e.visible());
        let mut e = Engine::default();
        typ_ctx(&mut e, "word;fir", &ctx);
        assert!(!e.visible());
    }

    fn expanding() -> Vec<Custom> {
        vec![
            Custom { name: "kkem".into(), text: Some("me@example.com".into()), expand: true, ..Default::default() },
            Custom { name: "lol".into(), emoji: Some("😂".into()), ..Default::default() },
        ]
    }

    #[test]
    fn text_expansion() {
        let usage = HashMap::new();
        let custom = expanding();
        let ctx = Ctx { custom: &custom, ..ctx(&usage) };
        let mut e = Engine::default();
        let c = typ_ctx(&mut e, "hi kkem", &ctx).unwrap();
        assert_eq!(c.insert, Insert::text("me@example.com"));
        assert_eq!(c.backspaces, 3);
        assert_eq!(c.name, "custom:kkem");
        // At the very start, case-insensitive, and again right after an expansion's boundary.
        let mut e = Engine::default();
        assert!(typ_ctx(&mut e, "KKEM", &ctx).is_some());
        assert!(typ_ctx(&mut e, " kkem", &ctx).is_some());
        // Not inside a word, after a hyphen, or for entries without expand.
        for s in ["skkem", "x-kkem", "a_kkem", "lol", "kke m"] {
            let mut e = Engine::default();
            assert_eq!(typ_ctx(&mut e, s, &ctx), None, "{s}");
        }
        // A trigger token wins: :kkem shows the popup instead.
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, ":kkem", &ctx), None);
        assert!(e.visible());
    }

    #[test]
    fn preferred_emoji_first() {
        let usage = HashMap::new();
        let names = |q: &str, ctx: &Ctx| -> Vec<String> {
            let mut e = Engine::default();
            typ_ctx(&mut e, q, ctx);
            e.matches
                .iter()
                .filter_map(|h| if let Hit::Emoji(i) = h { Some(db()[*i].name().to_owned()) } else { None })
                .collect()
        };
        // Without a preference, 😓 :sweat: beats 😅 :sweat_smile:.
        assert_eq!(names(":swe", &ctx(&usage))[0], "sweat");
        let preferred = vec!["sweat_smile".to_owned()];
        let ctx = Ctx { preferred: &preferred, ..ctx(&usage) };
        assert_eq!(names(":swe", &ctx)[..2], ["sweat_smile", "sweat"]);
        assert_eq!(names(":sweat", &ctx)[..2], ["sweat_smile", "sweat"]);
        // A later word of the name doesn't count: :smile still puts 😄 first.
        assert_eq!(names(":smile", &ctx)[0], "smile");
        // :sweat: still inserts 😓.
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, ":sweat:", &ctx).unwrap().insert, Insert::Type("😓".into()));
    }

    #[test]
    fn hidden_emoji_not_offered() {
        let usage = HashMap::new();
        let hidden = vec!["joy".to_owned(), "tada".to_owned()];
        let custom = mine();
        let ctx = Ctx { hidden: &hidden, custom: &custom, ..ctx(&usage) };
        let mut e = Engine::default();
        typ_ctx(&mut e, ":jo", &ctx);
        let joy = crate::data::exact(db(), "joy").unwrap();
        assert!(!e.matches.contains(&Hit::Emoji(joy)));
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, "nice :tada:", &ctx), None);
        // The user's own shortcut to 😂 still works.
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, ":lol:", &ctx).unwrap().insert, Insert::Type("😂".into()));
    }

    #[test]
    fn closing_colon_prefers_custom() {
        let usage = HashMap::new();
        let custom = mine();
        let ctx = Ctx { custom: &custom, ..ctx(&usage) };
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, "hot :fire:", &ctx).unwrap().insert, Insert::Type("🚒".into()));
        let c = typ_ctx(&mut e, " :partyparrot:", &ctx).unwrap();
        assert_eq!(c.insert, Insert::Image("partyparrot.gif".into()));
        assert_eq!(c.backspaces, 12);
        // Built-in names still work.
        assert_eq!(typ_ctx(&mut e, " :tada:", &ctx).unwrap().insert, Insert::Type("🎉".into()));
    }

    #[test]
    fn skipped_apps_offer_only_custom() {
        let usage = HashMap::new();
        let custom = mine();
        let ctx = Ctx { custom: &custom, builtin: false, ..ctx(&usage) };
        let mut e = Engine::default();
        typ_ctx(&mut e, ":lo", &ctx);
        assert_eq!(e.matches, vec![Hit::Custom(0)]);
        e.reset();
        typ_ctx(&mut e, ":smi", &ctx);
        assert!(!e.visible());
        assert!(typ_ctx(&mut e, " :tada:", &ctx).is_none());
        assert!(typ_ctx(&mut e, " :shrug:", &ctx).is_some());
    }

    #[test]
    fn custom_usage_boost() {
        let custom = vec![
            Custom { name: "aaa".into(), emoji: Some("😀".into()), ..Default::default() },
            Custom { name: "aab".into(), emoji: Some("😁".into()), ..Default::default() },
        ];
        let mut usage = HashMap::new();
        let mut e = Engine::default();
        typ_ctx(&mut e, ":aa", &Ctx { custom: &custom, ..ctx(&usage) });
        assert_eq!(e.matches[0], Hit::Custom(0));
        usage.insert("custom:aab".to_owned(), 5);
        e.reset();
        typ_ctx(&mut e, ":aa", &Ctx { custom: &custom, ..ctx(&usage) });
        assert_eq!(e.matches[0], Hit::Custom(1));
    }

    #[test]
    fn text_typed_or_pasted() {
        assert_eq!(Insert::text(r"¯\_(ツ)_/¯"), Insert::Type(r"¯\_(ツ)_/¯".into()));
        assert_eq!(Insert::text("a\nb"), Insert::Paste("a\nb".into()));
        assert!(matches!(Insert::text(&"x".repeat(200)), Insert::Type(_)));
        assert!(matches!(Insert::text(&"x".repeat(201)), Insert::Paste(_)));
        let usage = HashMap::new();
        let custom = mine();
        let ctx = Ctx { custom: &custom, ..ctx(&usage) };
        let mut e = Engine::default();
        assert_eq!(typ_ctx(&mut e, ":sig:", &ctx).unwrap().insert, Insert::Paste("Thanks,\nPat".into()));
    }
}
