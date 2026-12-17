# EmojiPop

Type `:` and a few letters in any app on Windows or macOS, then pick an emoji from a popup at the cursor.

![Typing ":fir" in a text field opens a popup listing fire, fireworks, firefighter and more](assets/screenshot.png)

- `:fir` shows 🔥 and friends. **Enter** or **Tab** inserts the highlighted one, **↑/↓** move, **Esc** closes, a click picks a row.
- Typing a full shortcode with the closing colon (`:tada:`) inserts 🎉 straight away.
- A colon right after a letter or digit never triggers, so `12:30` and `http://` are left alone.
- Emoji you use often move up the list.
- Stays out of apps and sites that already have a `:emoji:` picker. Slack, Discord and x.com are skipped
  by default; add any app or website (`example.com`) in Settings.
- Lives in the notification area on Windows and the menu bar on the Mac. Settings: on/off, skin tone, how many
  letters before suggestions appear, start at sign-in, and the list of skipped apps and sites.
- Native on both: Rust and Win32 on Windows (x64 and ARM64), Swift and AppKit on Apple Silicon Macs. Small, free,
  open source, and it never connects to the internet.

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

Settings live in `%APPDATA%\EmojiPop\settings.json`.

## Install on a Mac

Download **EmojiPop.dmg** from [Releases](https://github.com/pcamp96/emojipop/releases/latest), drag EmojiPop to
Applications and open it. A welcome window walks you through the two permissions it needs (Accessibility and
Input Monitoring). Needs an Apple Silicon Mac (M1 or later) and macOS 13 or later. The app is signed by
Patrick Campanale and notarized by Apple.

Everything Mac-specific (permissions, settings, limits, how it's built) is in [macos/README.md](macos/README.md).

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
| Installer (Inno Setup) | [installer/emojipop.iss](installer/emojipop.iss) |

The replacement sends one backspace per typed character (the colon plus the query), then the emoji as
Unicode key events. Our own injected keys carry a marker so the hook ignores them.

EmojiPop never connects to the internet.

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
