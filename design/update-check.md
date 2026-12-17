# Update check (0.4.1)

Shared spec for Windows and macOS. EmojiPop tells people about new versions without telemetry: it only ever
fetches one static file, and only after the user said yes once.

## settings.json

Three new fields; older files load with the defaults.

```json
{ "update_check": null, "last_update_check": 0, "notified_version": "" }
```

- `update_check`: `null` = not asked yet (default), `true` = check once a day, `false` = never check.
- `last_update_check`: Unix seconds of the last attempt (success or not). Default `0`.
- `notified_version`: the newest version the user was already notified about, so each version notifies once.

## Asking once

When `update_check` is `null`, ask once:

- **New installs:** as part of first run (Mac: the last step of the welcome window; Windows: a small dialog a
  few seconds after the first start, after the welcome notification).
- **Upgrades from 0.4.0 and earlier:** a small dialog a few seconds after launch.

Text (same on both):

> **Get told about updates?**
> EmojiPop can check emojipop.campanale.me once a day for a new version. Only that one small file is
> fetched. Nothing about you or what you type is sent. You can change this any time in Settings.
>
> [Check once a day] [No thanks]

- Default button: **Check once a day**. Closing the dialog any other way counts as **No thanks** (it is never
  asked again either way).
- Choosing yes runs a first check right away.

Settings › General gets a checkbox **Check for updates once a day** bound to `update_check` (unchecked while
`null`; ticking it sets `true`, unticking sets `false`).

## The check

- Only when `update_check` is `true`. At launch (after about 1 minute) and then on a timer (every few hours),
  check if `now - last_update_check >= 24 h` (a `last_update_check` in the future, after the clock was set
  back, also counts as due). Set `last_update_check` before the request, so a failing network
  is never retried more than once a day.
- `GET https://emojipop.campanale.me/version.json`. HTTPS only, no cookies, no cache, no credentials,
  `User-Agent: EmojiPop` (no version, no OS), 15 s timeout, read at most 4 KB. Nothing else is sent.
- Response: `{"version": "0.4.1"}`. Only `version` is read. It must match `^\d{1,4}\.\d{1,4}\.\d{1,4}$`;
  anything else is ignored. Compare numerically (major, minor, patch) with the running version.
- Errors are silent.
- The site is GitHub Pages; Pages gives the owner no request logs, so no one sees who checks.

## When there's a newer version

- The menu (tray menu on Windows, menu bar menu on the Mac) shows **Update to 0.4.2…** at the top for as
  long as the app runs.
  At launch, if `notified_version` is newer than the running version, the item shows again without a request.
- If `version != notified_version`: one system notification, "EmojiPop 0.4.2 is available. Click to update."
  Then `notified_version = version`.
- Download URLs are built from the version, never taken from the file:
  - Windows installer: `https://github.com/pcamp96/emojipop/releases/download/v<version>/EmojiPop-Setup.exe`
  - Mac: `https://github.com/pcamp96/emojipop/releases/download/v<version>/EmojiPop.dmg`
  - Release page: `https://github.com/pcamp96/emojipop/releases/tag/v<version>`
- **Windows** (menu item or notification click): download the installer to `%TEMP%`, check its Authenticode
  signature is valid and the signer is `Patrick Campanale`, then run it with
  `/SILENT /SUPPRESSMSGBOXES /NORESTART /TASKS=<startup or empty, matching the current Start-with-Windows
  setting>`. The installer closes the running copy and starts the new one. If anything fails, open the release
  page in the browser instead.
- **Mac** (menu item or notification click): open the DMG URL in the default browser.

## Releasing

`docs/version.json` holds the latest released version. Update it in the same push that goes out with the
GitHub release (the site and the release must go live together, as with the download buttons).
`scripts/release.sh` writes it from `Cargo.toml`.

## Tests

- Settings: old file loads with `update_check: null`; round trip of all three fields.
- Version parsing: `0.4.1` ok; `v0.4.1`, `0.4`, `0.4.1-beta`, `1.2.3.4`, `00000.1.1` rejected; numeric compare
  (`0.10.0 > 0.9.9`).
- Feed parsing: valid JSON with extra fields ok; missing or bad `version` → nothing; over 4 KB → nothing.
- URLs built from a version.
