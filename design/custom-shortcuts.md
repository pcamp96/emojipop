# Your own shortcuts, snippets and images (0.4.0)

Shared spec for Windows and macOS. Both apps must read and write the same `settings.json` fields and behave
the same way.

## What the user gets

1. **Your own name for any emoji** (also how you "rename" one): `:lol` → 😂. The built-in names keep
   working too, so `:joy:` still finds 😂.
2. **Text snippets**: `:shrug` → `¯\_(ツ)_/¯`, `:sig` → an email sign-off (may span several lines).
3. **Your own images and GIFs**: `:partyparrot` → an image file the user picked, pasted into the app.

All three are "your shortcuts". In the popup they always rank above built-in emoji.

## settings.json

Two new fields, next to the existing ones (`enabled`, `skin_tone`, `min_chars`, `excluded`, `welcomed`,
`usage`). Unknown fields must be ignored and kept defaults must apply when a field is missing, so older
settings files load unchanged.

```json
{
  "custom": [
    { "name": "lol", "emoji": "😂" },
    { "name": "shrug", "text": "¯\\_(ツ)_/¯" },
    { "name": "partyparrot", "image": "partyparrot.gif" }
  ],
  "custom_in_skipped": true
}
```

- `custom`: list in the user's order. Each entry has `name` plus exactly one of `emoji`, `text`, `image`.
  An entry with none or more than one is ignored (but kept in the file untouched is not required).
- `name`: the shortcode without colons. Lowercase. Allowed characters are the existing shortcode characters
  (`a-z`, `0-9`, `_`, `+`, `-`), 1 to 40 long. Unique among custom entries (case-insensitive). It may equal a
  built-in alias; the custom entry then wins.
- `emoji`: the emoji text exactly as it will be inserted. No skin tone is applied to it.
- `text`: any text, may contain `\n`.
- `image`: a file name inside the `images` folder next to `settings.json`
  (`%APPDATA%\EmojiPop\images\` on Windows, `~/Library/Application Support/EmojiPop/images/` on the Mac).
- `custom_in_skipped` (default `true`): in skipped apps and sites, still offer the user's own shortcuts
  (only those; built-in emoji stay off there).
- Usage counts for custom entries are stored in `usage` under the key `custom:<name>`.

### Images folder

- Adding an image copies the picked file into `images/` as `<name>.<ext>`, ext lowercased; `.jpeg` becomes
  `.jpg`. Allowed: `.png`, `.jpg`, `.jpeg`, `.gif`. Reject files over 10 MB with a clear message.
- If the name is taken by another file, add `-2`, `-3`… before the extension.
- Renaming a custom entry does not need to rename its file.
- Removing an entry deletes its file from `images/` if no other entry uses it. Its `custom:<name>` usage
  count stays (harmless, and it comes back if the name is added again).
- An entry whose file is missing still shows in Settings (marked missing) but never in the popup.

## Matching and ranking

- Same trigger rules as today (`:` not after a letter or digit, then shortcode characters, popup after
  `min_chars` letters).
- Custom entries match on `name` with the same scoring as a built-in alias (exact, prefix, segment after
  `_`/`-`, contains), and the usage boost from `custom:<name>`.
- Every matching custom entry ranks above every matching built-in emoji. Among custom entries, by score;
  ties keep the user's order.
- Closing colon: `:name:` with an exact custom `name` inserts that custom entry straight away (before the
  built-in lookup).
- `MAX_ROWS` (7) covers both together.

## Popup rows

- Emoji entry: the emoji, then `:name:` (typed part semibold), exactly like built-in rows.
- Text entry: a text glyph (`Aa`-style icon or `¶`, muted) in the emoji column, then `:name:`, then a muted
  one-line preview of the text (first line, truncated with …) to the right.
- Image entry: a 24×24 pt thumbnail in the emoji column (aspect fit, centered), then `:name:`. GIFs animate in
  the popup.

## Inserting

All kinds first delete what was typed (the colon and the query; plus the closing colon if there was one),
exactly as today.

- **Emoji**: typed as Unicode key events, as today.
- **Text**: if it has no line break and is at most 200 characters, typed as Unicode key events. Otherwise
  pasted (below).
- **Image**: pasted (below).

**Paste** = save the current clipboard, put the content on it, send Ctrl+V (Windows) / Cmd+V (Mac), wait about
500 ms, then put the saved clipboard back. Save and restore as much as each platform allows (all formats /
all pasteboard items with their types).

Image clipboard content, so the most apps accept it:

- Windows: the file as `CF_HDROP` (keeps GIF animation in apps that take files: Teams, Discord, Outlook,
  Slack), plus the registered `PNG` format and `CF_DIB` (first frame for GIFs) for apps that only take a
  bitmap (Word, OneNote, many web editors), plus for GIFs the registered `GIF` format with the raw file bytes.
- Mac: an `NSPasteboardItem` with the file URL (`public.file-url`), the raw file data under its own type
  (`com.compuserve.gif`, `public.png`, `public.jpeg`) and `public.tiff` of the first frame.

Apps that don't accept pasted images (plain text boxes) just get nothing; that's expected and documented.

Mac exception: Safari, Safari Technology Preview and Orion insert nothing when `public.file-url` is on the
pasteboard, so for them the item leaves the file URL out (the raw GIF data keeps the animation). Chrome on
the Mac only inserts a pasted image where the page handles pasting itself (Gmail, Slack); that's browser
behavior, not ours.

## Skipped apps and sites

When the foreground app or site is skipped:

- `custom_in_skipped` true: the engine runs with only the custom entries. The popup appears only if a custom
  entry matches. Built-in emoji never appear there.
- `custom_in_skipped` false: skipped completely, as today.

## Settings UI

A new section **Your shortcuts** (Windows: a "Your shortcuts" group in Settings with an **Edit shortcuts…** button that
opens its own window; Mac: its own tab or section):

- List: `:name:` and what it inserts (emoji, first line of text, or image file name; "file missing" when gone).
  The Mac list also shows a preview (emoji / text glyph / thumbnail); the Windows list is text only, and the
  Add/Edit dialog shows the image preview.
- **Add…**, **Edit…** (also double-click), **Remove**.
- Checkbox **Use my shortcuts in skipped apps** (`custom_in_skipped`).
- Add/Edit dialog:
  - **Shortcode** field (colons optional, stored without; lowercased; validated live; duplicate names refused).
  - **Inserts**: Emoji / Text / Image.
  - Emoji: a field that accepts either an emoji character or an existing shortcode (`joy`, `:joy:`) which is
    resolved to its emoji. Show the resolved emoji next to it. This is the "rename" path.
  - Text: multi-line field.
  - Image: **Choose image…** (png, jpg, gif) with a preview.
  - **Save** / **Cancel**. Save is disabled until valid.
- The rest of Settings stays as it is (General, skipped apps and sites, footer).

## Tests to add on both platforms

- Settings: round trip with all three kinds; old file without `custom` loads; invalid entries ignored;
  name validation and normalization (`:LoL:` → `lol`).
- Engine: custom ranks above built-in for the same query; exact `:name:` with closing colon inserts custom;
  skipped mode offers only custom entries; usage boost for `custom:<name>`.
- Emoji field resolution: `joy`, `:joy:` and `😂` all resolve to 😂; an unknown name is an error.
- Text insertion choice: single short line typed, multi-line or long pasted.
