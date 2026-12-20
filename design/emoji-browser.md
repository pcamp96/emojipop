# Emoji browser and hidden emoji (0.4.5)

Shared spec for Windows and macOS. A window that shows every emoji EmojiPop knows with its names, so people can
find one by looking, and can hide emoji they never want suggested.

## Opening it

- Menu (tray on Windows, menu bar on the Mac): **Browse emoji…**, right under **Settings…**.
- Settings › General: a **Browse emoji…** button next to **Edit shortcuts…** / in the Your shortcuts area.
- One window; opening it again brings it to the front. It is a normal window (taskbar/Dock while open on Windows;
  the Mac app stays a menu bar app and activates for it like Settings).

## Layout

```
┌ Browse emoji ───────────────────────────────────────────────┐
│ [Search emoji               ]  [All ▾]       1,870 emoji     │
│ ┌──────────────────────────────────────┐ ┌────────────────┐ │
│ │ Smileys & Emotion                    │ │      😂        │ │
│ │ 😀 😃 😄 😁 😆 😅 🤣 😂 🙂 🙃 ...      │ │ face with tears │ │
│ │ ...                                  │ │ of joy          │ │
│ │ People & Body                        │ │ :joy:           │ │
│ │ ...                                  │ │ laugh, weep     │ │
│ │                                      │ │ [Copy emoji]    │ │
│ │                                      │ │ [Hide]          │ │
│ │                                      │ │ [Add a name…]   │ │
│ └──────────────────────────────────────┘ └────────────────┘ │
│ Hidden emoji are never suggested. 3 hidden  [Show all again] │
└──────────────────────────────────────────────────────────────┘
```

- About 760×560 (Windows: DIPs, resizable, min 620×440; Mac: points, resizable).
- **Grid:** every emoji in gemoji order, grouped under the gemoji category headings, drawn in color, ~32 px glyphs
  in ~44 px cells, as many columns as fit. Skin tone from Settings applied to emoji that support it. Scrolls with
  wheel/trackpad and keyboard.
- **Search box** (focused on open): filters live as you type. Matches the shortcode names with the same scoring as
  the popup (so `fir` puts fire first), and also words of the description and the tags (`tears` finds 😂; gemoji has few tags, so not every synonym works). Leading
  and trailing colons are ignored. Results are one flat list, best first, with no headings. Empty search shows the
  full grouped grid. No matches: "No emoji match “xyz”."
- **Category menu:** All, then the nine gemoji categories, then **Hidden**. Picking one shows only that group (with the
  search still applied).
- **Count** at the right: "1,870 emoji", or "12 results" while searching.
- **Selection:** click or arrow keys select a cell (visible focus/selection ring). Hovering shows a tooltip with the
  first shortcode (`:joy:`). The first cell is selected when results change.
- **Details pane** for the selected emoji: the emoji large (~64 px), its description in sentence case, every
  shortcode as `:name:` (the first one emphasized), the tags in muted text, then buttons:
  - **Copy emoji** (also Enter, Ctrl/Cmd+C and double-click): puts the emoji, with the skin tone, on the clipboard and
    shows "Copied" briefly. This is a user action, so the clipboard is NOT restored.
  - **Hide from suggestions** / **Show in suggestions** (toggle; also Delete/Backspace on a selected cell).
  - **Add a name…**: opens the Add shortcut dialog with this emoji filled in (Windows: Edit shortcuts › Add; Mac:
    Your shortcuts › Add).
- **Hidden emoji** stay in the grid, drawn faded (about 35% opacity) with a small slash/eye-off mark, so they're easy
  to find and bring back.
- **Footer:** "Hidden emoji are never suggested." plus "N hidden" and **Show all again** (asks "Show all N hidden
  emoji again?" first) when N > 0.
- Esc closes the window (when the search box is empty; otherwise first clears the search).

## Hidden emoji

- `settings.json` gets `"hidden": []`, a list of the emoji's **first alias** (`"joy"`), sorted, no duplicates. Older
  files load with an empty list. Unknown names in the list are kept but ignored.
- Hidden emoji never appear in the popup and `:name:` with the closing colon does not insert them (it types
  through, as for an unknown name).
- Your own shortcuts are not affected: a shortcut whose emoji is hidden still works.
- Usage counts are kept.
- Changes save immediately and take effect in the popup right away.

### Suggested first (macOS 0.4.9; Windows in its next release)

For people who want one emoji ahead of another without hiding the other (😅 before 😓).

- Details pane: **Suggest first** / **Don't suggest first**, between Copy emoji and Hide from suggestions.
- `settings.json` gets `"preferred": []`, the same form as `hidden` (first alias, sorted, unique). Older files load
  with an empty list. An emoji can't be in both: suggesting a hidden emoji first unhides it, hiding a preferred one
  drops the preference, and a file that has one in both lists loads it as hidden only.
- Ranking: a preferred emoji comes before every emoji that isn't preferred **when the query is the start of one of
  its shortcodes** (exact or prefix match of any alias). Among preferred emoji, and among the rest, the usual order
  (score plus usage). Matches only by a later word of a name, a tag or the description don't count, so preferring
  😅 `sweat_smile` moves it ahead for `swe` and `sweat` but not for `smile`.
- `:name:` with the closing colon is unchanged: it inserts the emoji with exactly that name.
- Your own shortcuts still come before all built-in emoji.
- Grid: preferred emoji get a small gold star at the bottom right. Category menu: **Suggested first**, just before
  **Hidden**. Empty: "No emoji are suggested first."

## Tests

- Settings: old file loads with `hidden` empty; round trip.
- Hidden emoji are left out of search results and exact `:name:` match; others unchanged; a custom shortcut to a
  hidden emoji still resolves.
- Browser search: `fir` → fire first; `tears` finds joy; `:joy:` with colons works; `zzzq` → nothing; category filter.
- Hide/unhide keeps the list sorted and unique.
- Suggested first: old file loads with `preferred` empty; sorted and unique; hide and prefer exclude each other;
  with `sweat_smile` preferred, `swe` and `sweat` list it before `sweat`, `smile` still starts with 😄, and `:sweat:`
  still inserts 😓.

# Also in 0.4.5

## Trigger key

- Settings › General: **Start suggestions with** — a menu of `:` Colon (default), `;` Semicolon, `\` Backslash,
  `` ` `` Backtick.
- `settings.json`: `"trigger": ":"` (a one-character string; anything else loads as `:`).
- The chosen character replaces `:` everywhere in typing: it opens a token (same rule: not right after a letter or
  digit) and closes one for direct insert (`;tada;`). The popup labels and the browser show names with it
  (`;tada;`). Your shortcut names are unchanged (the dialogs still accept and strip a leading/trailing `:` and the
  trigger character).
- Characters that can be part of a name (`-`, `+`, `_`, letters, digits) are not offered.

## Skin tone picker

- Replaces the Skin tone dropdown in Settings › General with a row of six swatches: 👋 👋🏻 👋🏼 👋🏽 👋🏾 👋🏿 drawn
  in color, about 32 px each in ~40 px buttons, the selected one with an accent ring (and the focus ring when
  focused). Clicking one applies it at once.
- Accessible names: "Default skin tone (yellow)", "Light skin tone", "Medium-light skin tone", "Medium skin tone",
  "Medium-dark skin tone", "Dark skin tone". Keyboard: Tab to the row, arrows move and select (radio group).
- Same `skin_tone` field (0–5).

## Text expansion

Like TextExpander: some of your own shortcuts can expand without the trigger character.

- The Add/Edit shortcut dialog gets a checkbox **Expand as soon as I type the name (no colon)** (the trigger
  character shown in it). Off by default. Allowed for all three kinds (text, emoji, image).
- `settings.json`: each custom entry gets `"expand": true` (left out when false; older files load as false).
- When on, typing the name as a whole word expands it the moment its last letter is typed: `kkem` → your email.
  "Whole word" means the name starts right after the start of typing, a space, a line break or any character that
  isn't a letter, digit, `_`, `+` or `-` (so `skkem` or `x-kkem` don't expand). Case-insensitive.
- The last key is swallowed and the typed letters before it are backspaced, then the content is inserted the same
  way as with the trigger (short text typed, long text pasted, images pasted, emoji typed).
- No popup and no expansion while a trigger token is open (`:kkem` still shows the popup and works as before).
- Follows the same rules as your shortcuts in skipped apps and sites (`custom_in_skipped`).
- Usage counts as a use of that shortcut.
- The shortcuts list shows expanding entries with a marker (Windows: the name column reads `kkem  (expands)`;
  Mac: a small "Expands" tag).
- Hint under the checkbox: "Pick a name you'd never type by accident, like kkem."

## Tests (also)

- Settings: `trigger` defaults to `:`; invalid values load as `:`.
- Expansion: `hi kkem` expands at the final `m` with 3 backspaces; `skkem` and `x-kkem` don't; `:kkem` opens the popup instead; off when `expand` is false; in skipped apps only if `custom_in_skipped`; round trip of `expand`.
- Engine with trigger `;`: `;fir` opens suggestions, `;tada;` inserts, `:fir` does nothing, `word;x` doesn't trigger.
