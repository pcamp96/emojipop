# EmojiPop

Type `:` and a few letters anywhere in Windows, then pick an emoji from a popup at the cursor.

- `:fir` shows 🔥 and friends. **Enter** or **Tab** inserts the highlighted one, **↑/↓** move, **Esc** closes, a click picks a row.
- Typing a full shortcode with the closing colon (`:tada:`) inserts 🎉 straight away.
- A colon right after a letter or digit never triggers, so `12:30` and `http://` are left alone.
- Emoji you use often move up the list. Tray menu: on/off, skin tone, start with Windows, quit.

One 780 KB exe, no installer, no runtime. Settings live in `%APPDATA%\EmojiPop\settings.json`.

## How it works

| Piece | File |
|---|---|
| Keystroke state machine (no Win32, unit tested) | [src/engine.rs](src/engine.rs) |
| Low-level keyboard/mouse hooks on their own thread, `SendInput` replacement | [src/hook.rs](src/hook.rs) |
| Caret position: `GetGUIThreadInfo`, then MSAA (Chromium/Electron), then UI Automation | [src/caret.rs](src/caret.rs) |
| Popup: topmost, never activates, Direct2D/DirectWrite so emoji draw in color | [src/popup.rs](src/popup.rs) |
| Tray icon and menu | [src/tray.rs](src/tray.rs) |
| Shortcode search and skin tones | [src/data.rs](src/data.rs) |

The replacement sends one backspace per typed character (the colon plus the query), then the emoji as
Unicode key events. Our own injected keys carry a marker so the hook ignores them.

## Limits

- Windows doesn't let an unelevated app see keys typed into apps running as administrator, so EmojiPop does nothing there.
- If an app exposes no caret position at all, the popup appears at the mouse pointer.
- Password fields and other apps that enable secure input are unaffected by design.

## Build

```sh
cargo test
cargo build --release              # target/release/emojipop.exe
scripts/release.sh                 # tests, builds, signs dist/EmojiPop.exe with Azure Trusted Signing
```

`release.sh` needs `az login`, [jsign](https://ebourg.github.io/jsign/) and
`scripts/signing.local.env` (copy `signing.example.env`). `scripts/make_icon.py` redraws the icon.

## Credits

Emoji names and keywords come from [gemoji](https://github.com/github/gemoji) (MIT, see
[data/GEMOJI-LICENSE](data/GEMOJI-LICENSE)). The emoji themselves are drawn by Windows' Segoe UI Emoji;
no emoji artwork is bundled.
