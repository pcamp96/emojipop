# EmojiPop for macOS

Type `:` and a few letters in any app on your Mac, then pick an emoji from a popup at the text cursor.
It's the same app as EmojiPop for Windows, built natively for macOS (Swift, AppKit and SwiftUI), with the
same shortcodes, search ranking, settings and skipped apps and sites.

- `:fir` shows 🔥 and friends. **Return** or **Tab** inserts the highlighted one, **↑/↓** move, **Esc** closes,
  a click picks a row without taking focus from the app you're typing in.
- Typing a full shortcode with the closing colon (`:tada:`) inserts 🎉 straight away.
- A colon right after a letter or digit never triggers, so `12:30` and `http://` are left alone. You can start
  names with `;`, `\` or `` ` `` instead of `:` (Settings › General › **Start suggestions with**).
- Emoji you use often move up the list.
- **Your shortcuts**: give any emoji your own name (`:lol` → 😂, while `:joy:` keeps working), save text
  snippets (`:shrug` → `¯\_(ツ)_/¯`, or a multi-line sign-off), and add your own images and GIFs
  (`:partyparrot`). They always come first in the list.
- Stays out of apps and sites that already have a `:emoji:` picker. Slack, Discord, slack.com, discord.com,
  x.com and twitter.com are skipped by default; add any app or website in Settings.
- Lives in the menu bar: **Settings…**, **Enabled** and **Quit EmojiPop**. While the Settings window is open, EmojiPop also shows in the Dock (and ⌘-Tab); closing Settings (or pressing ⌘Q) takes it out again. Quit from the menu bar menu or the Dock icon.
- **Browse emoji** (menu bar menu): every emoji with its names, searchable, so you can find one by looking, copy
  it, give it your own name, hide it from suggestions, or suggest it first.
- **Text expansion**: mark one of your shortcuts **Expand as soon as I type the name** and typing `kkem` (any name
  you pick) inserts your text, no colon needed.
- Optional update check: if you say yes when asked, EmojiPop looks for a new version once a day and tells you.

Requires an Apple Silicon Mac (M1 or later) with macOS 13 Ventura or later.

## Install

1. Download **EmojiPop.dmg** from [Releases](https://github.com/pcamp96/emojipop/releases/latest), open it and
   drag **EmojiPop** to **Applications**.
2. Open EmojiPop. A welcome window asks for two permissions; click **Open Settings** next to each and turn
   EmojiPop on in the list:
   - **Accessibility** (System Settings › Privacy & Security › Accessibility) to find the text cursor and type
     the emoji you pick.
   - **Input Monitoring** (System Settings › Privacy & Security › Input Monitoring) to notice the letters you
     type after a colon.

   The window ticks each one off as you allow it. No relaunch is needed.
3. EmojiPop now lives in the menu bar (the `:)` icon). Turn on **Start at login** in Settings to keep it running.

Releases are signed with a Developer ID (Patrick Campanale, team 7YRDJ7AV9J) and notarized by Apple.

Opening EmojiPop again while it's running opens Settings. To quit, use **Quit EmojiPop** in the menu bar menu.

## Settings

The Settings window has the same options as on Windows, in three tabs:

- **General**: **Enabled**, **Start at login** (a standard macOS login item; you can also see it in System
  Settings › General › Login Items), **Skin tone** (six 👋 swatches: click one, or Tab to the row and use the
  arrow keys), **Start suggestions with** (`:` Colon, `;` Semicolon, `\` Backslash or `` ` `` Backtick),
  **Check for updates once a day**, and **Show suggestions after** 1, 2 or 3 letters.
- **Skipped apps and sites** ("Turned off in these apps and websites"): add an open app with **Add Open App**, or type an app name
  (`Slack`), a bundle ID (`com.tinyspeck.slackmacgap`) or a website (`example.com`, which also covers its
  subdomains). Remove entries with the minus button; **Restore Defaults** brings back the original list.
- **Clear Usage History…** (on General) resets the "used often" ordering.
- **Your shortcuts**: see below.

## Your shortcuts

In Settings › **Your shortcuts**, click **Add…** (or select one and click **Edit…**, or double-click it):

- **Shortcode**: the name you'll type, without colons (they're optional and removed). Letters, digits, `_`,
  `+` and `-`, up to 40 characters, stored lowercase. It may be the same as a built-in name; yours wins.
- **Inserts**:
  - **Emoji**: paste an emoji, or type an existing shortcode (`joy` or `:joy:`) and EmojiPop fills in its
    emoji. That's how you rename one: the built-in name keeps working too. No skin tone is applied.
  - **Text**: anything, including line breaks. One short line (up to 200 characters) is typed; longer or
    multi-line text is pasted.
  - **Image**: **Choose Image…** picks a PNG, JPEG or GIF up to 10 MB. EmojiPop copies it into
    `~/Library/Application Support/EmojiPop/images/` (so moving the original later is fine) and pastes it when
    you pick it. GIFs animate in the list and in apps that keep them animated.
- **Expand as soon as I type the name (no colon)**: typing the name as a whole word inserts it the moment you
  type its last letter, like TextExpander. "Whole word" means it starts after a space, a line break, punctuation
  or the start of typing (so `skkem` and `x-kkem` don't expand). Pick a name you'd never type by accident. It
  doesn't expand inside a `:` name (`:kkem` shows the list as usual), and it follows **Use my shortcuts in
  skipped apps**. Expanding shortcuts show an "Expands" tag in the list. If macOS has its own Text Replacement for
  the same name (System Settings › Keyboard › Text Replacements), both will try to act on it; use one or the other.
- **Remove** deletes the shortcut (and its copied image, unless another shortcut uses it). If an image file goes
  missing, the shortcut shows "file missing" in Settings and stays out of the popup.
- **Use my shortcuts in skipped apps** (on by default): in skipped apps and sites, EmojiPop still offers your
  own shortcuts, and only those. Turn it off to stay out of skipped apps completely.

Pasting puts the snippet or image on the clipboard, presses ⌘V for you, and about half a second later puts back
whatever was on the clipboard before (every item and type). If you copy something yourself in that half
second, EmojiPop leaves your new copy alone. Nothing is pasted into password fields.

Images go on the clipboard as the file itself (`public.file-url`), the raw image data under its own type
(`com.compuserve.gif`, `public.png` or `public.jpeg`) and a TIFF of the first frame, so most apps find something
they accept. TextEdit (rich text), Notes, Mail and chat apps embed the image; web apps such as Gmail or Slack in
a browser get the original file, so GIFs stay animated. Plain-text fields (a text box, a terminal) get nothing.

Settings live in `~/Library/Application Support/EmojiPop/settings.json`, with the same field names as the
Windows `settings.json` (`enabled`, `skin_tone`, `min_chars`, `excluded`, `welcomed`, `usage`, `custom`,
`custom_in_skipped`, `hidden`, `preferred`, `trigger`, and per shortcut `expand`; see [design/](../design/)). On the Mac,
app entries are bundle IDs or app names instead of `.exe` names. A Windows entry like `slack.exe` still works
as the app name `slack`.

Set `EMOJIPOP_LOG=1` in the environment (for example, `EMOJIPOP_LOG=1 /Applications/EmojiPop.app/Contents/MacOS/EmojiPop`)
to log why an app or site was skipped to `$TMPDIR/emojipop.log`. The same lines always go to the unified log:
`log stream --predicate 'subsystem == "me.campanale.EmojiPop"'`.

## Browse emoji

**Browse emoji…** in the menu bar menu (or in Settings › Your shortcuts) opens a window with every emoji EmojiPop
knows, in color, grouped by category, with your skin tone applied.

- **Search** (focused when it opens) filters as you type: shortcodes are ranked like the popup (`fir` puts 🔥
  first), and words of the description and gemoji's tags match too (`tears` finds 😂). Colons are ignored; every
  word must match. The menu next to it shows one category, **Suggested first** or **Hidden**.
- Click an emoji or use the arrow keys (↓ from the search box moves into the grid). The panel on the right shows it
  large with its description, every shortcode and its tags, and:
  - **Copy emoji** (also Return, ⌘C or a double-click) puts it on the clipboard.
  - **Suggest first** / **Don't suggest first**. When what you type is the start of one of the emoji's names, it
    comes before the other matches (`:swe` and `:sweat` both list 😅 before 😓 once 😅 is suggested first). The
    others stay in the list. Marked with a small star in the grid. Suggesting a hidden emoji first shows it again.
  - **Hide from suggestions** / **Show in suggestions** (also Delete). Hidden emoji never appear in the popup, and
    typing their full `:name:` types through. They stay in the window, faded with a small eye-slash mark. Your own
    shortcuts to a hidden emoji keep working, and usage counts are kept.
  - **Add a name…** opens Settings › Your shortcuts › Add with the emoji filled in.
- The footer counts hidden emoji; **Show all again** brings them all back (after asking).
- Esc clears the search, then closes the window.

Hidden emoji are stored in `settings.json` as `hidden`, a sorted list of each emoji's first shortcode (`["joy"]`),
and emoji suggested first as `preferred`, in the same form.

## Update check (opt-in)

EmojiPop asks once whether to check for updates: new users as the last step of the welcome window, people
upgrading from 0.4.0 or earlier in a small dialog a few seconds after launch. **Check once a day** turns it on and
checks right away; **No thanks**, or closing the dialog, turns it off. Either way it's never asked again, and you
can change it any time with **Check for updates once a day** in Settings › General.

When it's on, EmojiPop does exactly this, at most once every 24 hours (first about a minute after launch, then on
a timer every few hours):

- `GET https://emojipop.campanale.me/version.json`, a static file that holds only `{"version": "0.4.1"}`.
- HTTPS only, no cookies, no cache, no stored credentials, `User-Agent: EmojiPop` (no version, no system details),
  a 15-second timeout, and it stops reading after 4 KB. Nothing about you or what you type is sent, and the site
  (GitHub Pages) gives no one request logs.
- The time of the attempt is saved before the request, so a failing network is retried once a day at most.
  Errors are silent.

If the file names a newer version, **Update to 0.4.2…** appears at the top of the menu bar menu, and you get one
notification per version ("EmojiPop 0.4.2 is available. Click to update."). macOS asks for notification
permission only then; if you say no, the menu item is enough. Either one updates EmojiPop in place (0.5.0 and
later):

- It downloads `https://github.com/pcamp96/emojipop/releases/download/v<version>/EmojiPop.dmg` (the link is built
  from the version number, never taken from the file; HTTPS only, at most 100 MB) in a small window with a
  progress bar and **Cancel**.
- It opens the disk image out of sight, copies `EmojiPop.app` out, and checks it before touching anything: it must
  be EmojiPop (`me.campanale.EmojiPop`), signed with Patrick Campanale's Developer ID (team `7YRDJ7AV9J`),
  notarized by Apple, and the version that was announced.
- It replaces the running copy where it is, quits and starts the new one. Settings, your shortcuts and the
  Accessibility and Input Monitoring permissions carry over (macOS ties them to the signature, which stays the
  same).
- When this copy can't replace itself (running from the disk image or from a translocated copy, or a folder you
  can't write to) it opens the DMG link in your browser instead, as before. If any step fails, an alert says why
  and offers **Download**, which does the same.

**Check for updates…** in the menu bar menu (or **Check now** next to the toggle in Settings › General) checks
right away, whether daily checks are on, off or never answered, and never changes that setting. It makes the same
single request, and it always answers in a small alert: a newer version (**Update now** updates as above,
**Later** doesn't), "You're up to date", or "Couldn't check for updates". With daily checks on, it also counts as
that day's check. If a daily check is already on its way, it waits for that one instead of asking twice.

The answer and the check times are stored in `settings.json` as `update_check` (`null` until asked, then `true`
or `false`), `last_update_check` (Unix seconds) and `notified_version`, the same fields as on Windows
([design/update-check.md](../design/update-check.md)).

## How it works

| Piece | File |
|---|---|
| Keystroke state machine, search and skin tones, settings rules, popup placement (no AppKit, unit tested) | [Sources/EmojiPopCore](Sources/EmojiPopCore) |
| `CGEventTap` on its own thread; replacement typed as synthesized key events | [Sources/EmojiPop/KeyTap.swift](Sources/EmojiPop/KeyTap.swift) |
| Caret position through Accessibility (selected-range bounds, then WebKit/Chromium text markers) | [Sources/EmojiPop/Caret.swift](Sources/EmojiPop/Caret.swift) |
| Popup: a non-activating floating panel that follows light/dark mode and the accent color | [Sources/EmojiPop/Popup.swift](Sources/EmojiPop/Popup.swift) |
| Skipped apps (bundle ID or name) and sites (browser address read through Accessibility) | [Sources/EmojiPop/Exclusions.swift](Sources/EmojiPop/Exclusions.swift) |
| Your shortcuts: validation, emoji lookup, image files (no AppKit, unit tested) | [Sources/EmojiPopCore/Custom.swift](Sources/EmojiPopCore/Custom.swift) |
| Pasting snippets and images, with the clipboard saved and restored | [Sources/EmojiPop/Paster.swift](Sources/EmojiPop/Paster.swift) |
| Settings › Your shortcuts and the add/edit sheet | [Sources/EmojiPop/ShortcutsSettings.swift](Sources/EmojiPop/ShortcutsSettings.swift) |
| Update check: version and feed parsing, URLs (unit tested); the request, prompt and notification | [UpdateCheck.swift](Sources/EmojiPopCore/UpdateCheck.swift), [Updater.swift](Sources/EmojiPop/Updater.swift) |
| Browse emoji window (an `NSCollectionView` grid) | [Sources/EmojiPop/EmojiBrowser.swift](Sources/EmojiPop/EmojiBrowser.swift) |
| Menu bar menu, Settings window, welcome window | [StatusMenu.swift](Sources/EmojiPop/StatusMenu.swift), [SettingsWindow.swift](Sources/EmojiPop/SettingsWindow.swift), [Onboarding.swift](Sources/EmojiPop/Onboarding.swift) |

The core logic is a line-for-line port of the Windows `src/engine.rs`, `src/data.rs` and `src/settings.rs`,
and their unit tests are ported too. The emoji list is the same `data/emoji.json` (gemoji), copied into the
app bundle at build time.

The event tap sees key presses and decides which to swallow (Return, Tab, arrows and Esc while the popup is
open). Typed characters come from each event's own Unicode string, so any keyboard layout works. To insert an
emoji, EmojiPop sends one Delete per typed character (the colon plus the query), then the emoji as a Unicode key
event. Snippets and images are pasted instead (see Your shortcuts). Its own events, ⌘V included, carry a
marker so the tap ignores them. Accessibility lookups (caret, browser address)
run on background queues, never in the tap callback. If macOS disables the tap for being slow, EmojiPop turns
it back on right away. For Chromium and Electron apps, EmojiPop sets `AXManualAccessibility` (or
`AXEnhancedUserInterface` on older builds) so they report the caret.

EmojiPop connects to the internet only for the update check above, and only if you turned it on.

## Limits

- Password fields and anything else that turns on secure input are left alone by design: macOS doesn't
  deliver those keys to EmojiPop, and EmojiPop also checks `IsSecureEventInputEnabled()`.
- If an app exposes no caret position over Accessibility, the popup appears at the mouse pointer. Ghostty is one;
  Terminal, TextEdit, Notes, Safari and Chrome (inputs, text areas and rich-text editors) report the caret.
- Website detection reads the page address over Accessibility in Safari, Chrome, Edge, Brave, Arc, Vivaldi,
  Opera, Firefox and similar browsers. If a browser hides its address, x.com is still caught by its " / X" tab
  titles. EmojiPop never uses AppleScript, so it never asks for Automation access.
- Pasted images only land where the app accepts images. In Safari, EmojiPop leaves the file URL off the
  clipboard, because Safari's editors insert nothing when one is there; Safari still gets the original image
  data, so GIFs stay GIFs. Chrome only puts a pasted image into a page that handles pasting itself (as Gmail,
  Slack and most web editors do); a bare editable area gets nothing.
- Some shells don't know newer emoji widths and draw them as `<0001faa8>`. That's the shell's line editor; the
  emoji was typed correctly.

## Build

Needs Swift 5.9 or later (Xcode 15+) on an Apple Silicon Mac; built and tested with Xcode 27.3.

```sh
cd macos
swift test                         # unit tests (engine, search, settings, shortcuts, expansion, browser search, trigger, update check, popup placement)
scripts/build-app.sh               # build/EmojiPop.app, arm64, signed with your Developer ID identity
UNSIGNED=1 scripts/build-app.sh    # the same with an ad-hoc signature
cd .. && scripts/release-mac.sh    # tests, app, notarization, macos/dist/EmojiPop.dmg, verification
scripts/release-mac.sh --publish notes.md   # the same, then ships the release for Mac and Windows
```

### Shipping a release

One command ships both platforms. Bump `macos/VERSION` and the Windows version (`Cargo.toml`, `Cargo.lock`,
`app.rc`, `app.manifest`) to the same number, commit and push to `main`, write the release notes, then run
`scripts/release-mac.sh --publish notes.md`. After the usual build and checks it tags `vX.Y.Z`, creates a draft
GitHub release with the DMG, runs the **Release Windows** workflow on GitHub Actions (builds and tests x64 and
ARM64, signs with Azure Trusted Signing through OIDC, builds the signed installer and attaches the three Windows
files), publishes the release once all four files are there, and pushes `docs/version.json` so the apps' update
check offers it. Everything it needs (clean tree, pushed, matching versions, new tag, notarization) is checked
before the build; if a later step fails, the release stays a draft and nobody is notified.

`scripts/release-mac.sh` signs with the first "Developer ID Application" identity in the keychain (or
`SIGN_IDENTITY`). The app uses the hardened runtime and needs no entitlements (it isn't sandboxed, so the update check needs no
network entitlement). For notarization it uses either
a notarytool keychain profile named `emojipop-notary` (or `NOTARY_PROFILE`):

```sh
xcrun notarytool store-credentials emojipop-notary --apple-id <apple-id> --team-id 7YRDJ7AV9J
# prompts for an app-specific password from appleid.apple.com
```

or an App Store Connect API key: `NOTARY_KEY_PATH=AuthKey_XXXX.p8 NOTARY_KEY_ID=XXXX NOTARY_ISSUER=<issuer uuid>`.
It notarizes and staples the app, builds the DMG (with an Applications link), signs, notarizes and staples the
DMG, then checks everything with `codesign`, `stapler validate` and `spctl`. `SKIP_NOTARIZE=1` makes a signed but
un-notarized DMG.

macOS keeps Accessibility and Input Monitoring permission tied to the app's signature (bundle ID plus team), so
rebuilt and updated copies signed with the same Developer ID keep working without asking again.

### End-to-end test build

`TESTDRIVER=1 scripts/build-app.sh` compiles in a small test driver (never in releases; `release-mac.sh`
refuses to package a binary that contains it). With that build running, `swift run epctl '<json>'` types into
the frontmost app as synthetic key presses and reports what EmojiPop did. For example:
`{"cmd":"type","text":":fir{down}{enter}"}`, `{"cmd":"state"}` (popup rows, caret, skip decision),
`{"cmd":"focused"}` (text of the focused field), `{"cmd":"click","row":2}`, or
`{"cmd":"snapshot","what":"popup","path":"/tmp/p.png"}`. The driver uses EmojiPop's own Accessibility permission.

### CI

[.github/workflows/macos.yml](../.github/workflows/macos.yml) runs the unit tests and builds the app on an Apple
Silicon runner (`macos-15`) for every change under `macos/`. It signs and notarizes only when these repository
secrets exist (none are required for the test build):

| Secret | What |
|---|---|
| `MACOS_CERTIFICATE_P12` | Base64 of the Developer ID Application certificate and key, exported as .p12 |
| `MACOS_CERTIFICATE_PASSWORD` | The .p12 password |
| `NOTARY_API_KEY_P8` | Base64 of an App Store Connect API key (.p8) with Developer access |
| `NOTARY_API_KEY_ID` | That key's ID |
| `NOTARY_API_ISSUER_ID` | The issuer ID from App Store Connect › Users and Access › Integrations |

With only the certificate secrets, CI makes a signed, un-notarized DMG. The app and DMG are uploaded as the
`EmojiPop-macOS` artifact.
