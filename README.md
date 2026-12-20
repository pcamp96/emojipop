# EmojiPop

Type `:` and a few letters in any app on Windows or macOS, then pick an emoji from a popup at the cursor.

![Typing ":fir" in a text field opens a popup listing fire, fireworks, firefighter and more](assets/screenshot.png)

- `:fir` shows 🔥 and friends. **Enter** or **Tab** inserts the highlighted one, **↑/↓** move, **Esc** closes, a click picks a row.
- Typing a full shortcode with the closing colon (`:tada:`) inserts 🎉 straight away.
- A colon right after a letter or digit never triggers, so `12:30` and `http://` are left alone.
- Emoji you use often move up the list.
- **Your own shortcuts:** give any emoji your own name (`:lol` for 😂, the built-in names keep working), save
  text snippets (`:shrug` for `¯\_(ツ)_/¯`, or a whole email sign-off), and add your own PNG, JPG or GIF images
  (`:partyparrot`). They show above the built-in emoji. See [Your shortcuts](#your-shortcuts).
- **Text expansion:** mark a shortcut to expand as soon as you type its name, no colon needed, like a text
  expander. Type `kkem` and get your email address.
- **Browse emoji:** a window with every emoji and its names, searchable and grouped by category. Copy one, give
  it your own name, hide the ones you never want suggested, or put your favorite at the top of the list. See
  [Browse and hide emoji](#browse-and-hide-emoji).
- Don't like the colon? Start suggestions with `;`, `\` or `` ` `` instead.
- Stays out of apps and sites that already have a `:emoji:` picker. Slack, Discord and x.com are skipped
  by default; add any app or website (`example.com`) in Settings.
- Lives in the notification area on Windows and the menu bar on the Mac. Settings: on/off, skin tone, how many
  letters before suggestions appear, the trigger key, start at sign-in, the list of skipped apps and sites, and
  an optional once-a-day update check.
- Native on both: Rust and Win32 on Windows (x64 and ARM64), Swift and AppKit on Apple Silicon Macs. Small, free
  and open source. No telemetry and no account; the only thing it ever downloads is the update check, if you say
  yes to it. See [Updates](#updates).

**Website:** [emojipop.campanale.me](https://emojipop.campanale.me)

<details>
<summary>Watch it in action</summary>

![EmojiPop inserting emoji as you type in a notes window](assets/demo.gif)

</details>

## Install on Windows

Download **EmojiPop-Setup.exe** from [Releases](https://github.com/pcamp96/emojipop/releases/latest) and run it.
It installs for your user only (no admin prompt), adds a Start menu shortcut and can start EmojiPop when you sign in.
Uninstall it from **Settings › Apps** like anything else. Windows 10 (1607) or later, on x64 or ARM64: the same
installer puts the native ARM64 build on Windows on ARM PCs (Snapdragon and other Copilot+ PCs).

The installer and app are signed by Patrick Campanale. Each release also has the bare `EmojiPop.exe` (x64) and
`EmojiPop-arm64.exe` if you'd rather not install anything.

Settings live in `%APPDATA%\EmojiPop\settings.json`, and your images in `%APPDATA%\EmojiPop\images`.

## Install on a Mac

Download **EmojiPop.dmg** from [Releases](https://github.com/pcamp96/emojipop/releases/latest), drag EmojiPop to
Applications and open it. A welcome window walks you through the two permissions it needs (Accessibility and
Input Monitoring). Needs an Apple Silicon Mac (M1 or later) and macOS 13 or later. The app is signed by
Patrick Campanale and notarized by Apple.

Everything Mac-specific (permissions, settings, limits, how it's built) is in [macos/README.md](macos/README.md).

## Your shortcuts

Open Settings and choose **Edit shortcuts…** (Windows) or the **Your shortcuts** tab (Mac), then **Add…**:

- **Emoji:** paste an emoji or type the name of one (`joy`). That's also how you rename one: `:lol` → 😂.
- **Text:** anything up to a full paragraph. One short line is typed for you; longer text or text with line
  breaks is pasted.
- **Image:** pick a PNG, JPG or GIF up to 10 MB. EmojiPop keeps a copy next to its settings and pastes it,
  so it works anywhere you can paste a picture. Apps that take pasted files (Slack, Discord, Teams, Outlook,
  web apps in a browser) get the original file, so GIFs stay animated; others get a still picture of the
  first frame. Plain text boxes don't take pictures at all.

Pasting puts your snippet or image on the clipboard for a moment, then puts back what was there before (and
keeps it out of clipboard history). Your shortcuts also work in apps and sites that EmojiPop otherwise skips,
like Slack; turn that off with **Use my shortcuts in skipped apps and sites**.

### Text expansion

Tick **Expand as soon as I type the name** on a shortcut and it works like a text expander: type the name as
its own word and it's replaced right away, no colon and no popup. Name a shortcut `kkem` with your email
address as its text, and typing `kkem` puts in the address. It only fires at the start of a word, so
`skkem` and `x-kkem` stay as typed. Pick names you'd never type by accident.

## Browse and hide emoji

Choose **Browse emoji…** in the tray or menu bar menu, or in Settings, to see every emoji with its names and
tags. Search by any word (`fire`, `party`), or pick a category. Select one to copy it, give it your own name
(**Add a name…**), or **Hide from suggestions** so it never shows up in the popup again. Hidden emoji are
listed under **Hidden** in the category menu; bring one back with **Show in suggestions**, or all of them with
**Show all again**.

**Suggest first** puts an emoji ahead of the others whenever what you type is the start of one of its names, while
the rest stay in the list. Pick 😅 (`:sweat_smile:`) and choose **Suggest first**, and both `:swe` and `:sweat` list 😅
before 😓 (`:sweat:` with the closing colon still inserts 😓). `:smile` isn't the start of `sweat_smile`, so 😄
stays first there. These emoji get a small star in the browser and are listed under **Suggested first** in the
category menu.

![Browse emoji searching for sweat, with grinning face with sweat marked Suggest first](assets/suggest-first.png)

## Updates

EmojiPop asks once whether it may check for updates. If you say yes, it fetches
[emojipop.campanale.me/version.json](https://emojipop.campanale.me/version.json) once a day and does nothing
else: the request carries no version, no ID and no cookies, and nothing about you or what you type is sent. When
a newer version is out, **Update to 0.x.y…** appears at the top of the menu and you get one notification for it.

- **Windows:** EmojiPop downloads the installer from the GitHub release, checks that it's signed by Patrick
  Campanale, and runs it; your settings stay. If anything fails, it opens the release page instead.
- **Mac** (0.5.0 and later): EmojiPop downloads the new `EmojiPop.dmg` from the GitHub release, checks that the
  app inside is signed by Patrick Campanale and notarized by Apple, puts it in place of the old one and restarts.
  Your settings and permissions stay. If it can't (for example, it's running from the disk image), or anything
  fails, it opens the download in your browser instead.

To check right now, choose **Check for updates…** in the menu or **Check now** in Settings. It always tells you
what it found, and works even if the daily check is off. That request, and the download when you choose to
update, are the only times EmojiPop goes online.

Turn the daily check on or off any time with **Check for updates once a day** in Settings. If you say no and
never check by hand, EmojiPop never connects to the internet. The details are in
[design/update-check.md](design/update-check.md).

## Windows command line

| | |
|---|---|
| `EmojiPop.exe` | Starts EmojiPop, or opens Settings if it's already running |
| `EmojiPop.exe --background` | Starts without opening anything (used at sign-in) |
| `EmojiPop.exe --quit` | Closes the running copy |

Set the environment variable `EMOJIPOP_LOG=1` before starting it to log why an app or site was skipped to
`%TEMP%\emojipop.log`.

## How it works on Windows

The Mac version's internals are described in [macos/README.md](macos/README.md#how-it-works).

| Piece | File |
|---|---|
| Keystroke state machine (no Win32, unit tested) | [src/engine.rs](src/engine.rs) |
| Low-level keyboard/mouse hooks on their own thread, `SendInput` replacement | [src/hook.rs](src/hook.rs) |
| Caret position: `GetGUIThreadInfo`, then MSAA (Chromium/Electron), then UI Automation | [src/caret.rs](src/caret.rs) |
| Popup: topmost, never activates, Direct2D/DirectWrite so emoji draw in color | [src/popup.rs](src/popup.rs) |
| Skipped apps and sites: foreground process name, browser address bar via UI Automation | [src/context.rs](src/context.rs) |
| Settings window (native Win32 controls) and tray icon | [src/settings_ui.rs](src/settings_ui.rs), [src/tray.rs](src/tray.rs) |
| Shortcode search and skin tones | [src/data.rs](src/data.rs) |
| Your shortcuts: settings, paste with clipboard restore, image decoding (WIC) | [src/settings.rs](src/settings.rs), [src/clipboard.rs](src/clipboard.rs), [src/image.rs](src/image.rs) |
| Your shortcuts window and Add/Edit dialog | [src/shortcuts_ui.rs](src/shortcuts_ui.rs) |
| Browse emoji window, and color emoji in ordinary windows (Direct2D into a GDI DC) | [src/browser.rs](src/browser.rs), [src/emojidraw.rs](src/emojidraw.rs) |
| Update check: WinHTTP request, version compare, signed installer download | [src/update.rs](src/update.rs) |
| Installer (Inno Setup) | [installer/emojipop.iss](installer/emojipop.iss) |

The replacement sends one backspace per typed character (the colon plus the query), then the emoji as
Unicode key events. Our own injected keys carry a marker so the hook ignores them.

EmojiPop connects to the internet only for the update check, and only if you turned it on.

## Limits on Windows

- Windows doesn't let an unelevated app see keys typed into apps running as administrator, so EmojiPop does nothing there.
- If an app exposes no caret position at all, the popup appears at the mouse pointer.
- Password fields and other apps that enable secure input are unaffected by design.
- Website detection reads the address bar of Chrome, Edge, Firefox, Brave, Vivaldi, Opera, Arc and similar browsers.

## Build for Windows

For the Mac app, see [macos/README.md](macos/README.md#build).

```sh
cargo test
cargo build --release              # target/release/emojipop.exe
UNSIGNED=1 scripts/release.sh      # dist/EmojiPop.exe, EmojiPop-arm64.exe and EmojiPop-Setup.exe, unsigned
scripts/release.sh                 # the same, signed with Azure Trusted Signing
```

Releases don't need a Windows PC: `scripts/release-mac.sh --publish notes.md` on the Mac ships both platforms, and
the Windows files are built, signed and attached by the **Release Windows** workflow
([.github/workflows/release-windows.yml](.github/workflows/release-windows.yml)). See
[Shipping a release](macos/README.md#shipping-a-release).

The ARM64 build needs `rustup target add aarch64-pc-windows-msvc` and the Visual Studio "MSVC ARM64 build tools"
component. CI builds and tests both architectures natively ([.github/workflows/windows.yml](.github/workflows/windows.yml)).
The installer needs [Inno Setup 6](https://jrsoftware.org/isinfo.php) (`winget install JRSoftware.InnoSetup`).
Signing needs `az login`, Java, [jsign](https://ebourg.github.io/jsign/) and `scripts/signing.local.env`
(copy `signing.example.env`). `scripts/make_icon.py` and `scripts/make_installer_art.py` redraw the artwork.

The website is plain HTML in [docs/](docs/), served by GitHub Pages.

## License

EmojiPop is free software under the [GNU General Public License v3.0 or later](LICENSE).

## Credits

Emoji names and keywords come from [gemoji](https://github.com/github/gemoji) (MIT, see
[data/GEMOJI-LICENSE](data/GEMOJI-LICENSE)). The emoji themselves are drawn by the system font (Segoe UI Emoji on Windows, Apple Color Emoji on the Mac);
no emoji artwork is bundled.
