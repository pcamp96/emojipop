//! The typing state machine: watches keys after a `:` and decides when to show
//! suggestions, which keys to swallow, and what to replace. No Win32 in here.

use crate::data::{self, Emoji};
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

#[derive(Debug, Clone, PartialEq)]
pub struct Commit {
    /// Characters to delete before typing: the colon and the query.
    pub backspaces: usize,
    pub text: String,
    pub name: String,
}

#[derive(Default)]
pub struct Engine {
    active: bool,
    query: String,
    prev_word_char: bool,
    dismissed: bool,
    pub matches: Vec<usize>,
    pub sel: usize,
    /// Characters before suggestions show; 0 means MIN_QUERY.
    min_query: usize,
    /// Increments for every new `:` so the UI knows when to find the caret again.
    pub token: u64,
}

pub struct Ctx<'a> {
    pub db: &'a [Emoji],
    pub usage: &'a HashMap<String, u32>,
    pub skin_tone: u8,
    pub min_query: usize,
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
        self.matches = if self.query.len() >= self.min() {
            data::search(ctx.db, &self.query, ctx.usage, MAX_ROWS)
        } else {
            Vec::new()
        };
        self.sel = 0;
    }

    fn commit(&mut self, idx: usize, ctx: &Ctx) -> Commit {
        let e = &ctx.db[idx];
        let c = Commit {
            backspaces: self.query.chars().count() + 1,
            text: data::with_skin_tone(e, ctx.skin_tone),
            name: e.name().to_owned(),
        };
        self.reset();
        c
    }

    /// Commit the row at `row`, as when it's clicked.
    pub fn pick(&mut self, row: usize, ctx: &Ctx) -> Option<Commit> {
        if !self.visible() {
            return None;
        }
        let idx = *self.matches.get(row)?;
        Some(self.commit(idx, ctx))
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
                    let idx = self.matches[self.sel];
                    return (Swallow, Some(self.commit(idx, ctx)));
                }
                Key::Escape => {
                    self.dismissed = true;
                    return (Swallow, None);
                }
                _ => {}
            }
        }
        match key {
            Key::Char(':') => {
                if self.active && !self.query.is_empty() {
                    if let Some(idx) = data::exact(ctx.db, &self.query) {
                        return (Swallow, Some(self.commit(idx, ctx)));
                    }
                    // "12:30:45" or a word that isn't a shortcode: don't start a new token.
                    self.reset();
                    self.prev_word_char = true;
                } else if !self.prev_word_char {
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
                }
            }
            _ => self.reset(),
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

    fn typ(e: &mut Engine, s: &str) -> Option<Commit> {
        let usage = HashMap::new();
        let ctx = Ctx { db: db(), usage: &usage, skin_tone: 0, min_query: 2 };
        let mut last = None;
        for c in s.chars() {
            let (_, commit) = e.key(Key::Char(c), &ctx);
            if commit.is_some() {
                last = commit;
            }
        }
        last
    }

    fn press(e: &mut Engine, k: Key) -> (Verdict, Option<Commit>) {
        let usage = HashMap::new();
        e.key(k, &Ctx { db: db(), usage: &usage, skin_tone: 0, min_query: 2 })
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
        assert_eq!(c.text, "🔥");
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
        assert_eq!(c.text, "🎉");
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
        let ctx = Ctx { db: db(), usage: &usage, skin_tone: 0, min_query: 1 };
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
        let ctx = Ctx { db: db(), usage: &usage, skin_tone: 2, min_query: 2 };
        let c = e.pick(0, &ctx).unwrap();
        assert_eq!(c.text, "👍🏼");
        assert_eq!(c.backspaces, 7);
    }
}
