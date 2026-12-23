# browserer

A fast, native macOS browser picker. Set it as your default browser and choose where each link opens, or let rules send links straight to the right browser, profile, or app.

## Install

Requires macOS 14 or later, on Apple silicon or Intel.

```sh
brew install --cask hesennivas/tap/browserer
```

Or download the `.dmg` from [Releases](https://github.com/hesennivas/browserer/releases) and drag browserer to Applications.

Then open browserer and choose **Make browserer the Default Browser...** from its menu bar icon.

## Features

- **Instant picker** - appears at your pointer within a frame, with every installed browser listed once.
- **List or donut** - click a browser in a list, or move toward it in a ring around the pointer to open the link without a second click.
- **Liquid Glass** - on macOS 26 and later the picker and Settings are glass that follows your light or dark theme.
- **Browser profiles** - optionally list each Chrome, Firefox, and similar browser profile as its own choice.
- **Keyboard first** - press a target's hotkey, use the arrow keys, or type to filter.
- **Rules** - send links to a browser or profile by source app, domain, or path. Press ⌘⏎ in the picker to always open a site there.
- **Native apps** - Zoom, Figma, Linear, Spotify, and Slack links open in their apps when installed.
- **Clean links** - strips tracking parameters like `utm_source` and `fbclid` and unwraps redirect links.
- **Short-link expansion** - shows where `bit.ly`, `t.co`, and similar links really go before you open them.
- **Phishing hints** - highlights the real domain and flags plain HTTP, lookalike hostnames, and embedded credentials.
- **Link bursts** - links that arrive together queue up so you can handle them one by one.
- **Recent Links** - reopen recent links from the menu bar.
- **Settings app** - choose the browsers in the picker and their order, assign hotkeys, and manage rules, or edit the config file directly.
- **Updates** - checks for new versions once a day and shows a dot on the menu bar icon when one is out. Optionally installs them while you are away, never while a link is open.

Hold Option while clicking a link to skip rules and always get the picker.

## Keyboard shortcuts

| Shortcut | Effect |
| --- | --- |
| Hotkey, or Return | Open the target. |
| Arrow keys | Move the selection. |
| Type | Filter targets by name (list only). |
| Shift + open | Open in the background. |
| Option + open | Open in a private window (Chrome, Firefox, and similar browsers; not Safari). |
| ⌘⏎ | Open and always use this target for the site. |
| ⌘C | Copy the link. |
| Esc | Clear the filter, or skip the link. |

## Configuration

Settings are stored in `~/.config/browserer/config.toml` and reload as soon as you save. Most people only need the Settings app. See [docs/configuration.md](docs/configuration.md) for every option and the full rules syntax.

## Privacy

No telemetry. browserer goes online for two things, and you can turn off both in Settings: short-link expansion, and a daily update check that sends nothing but the app version. Everything else stays on your Mac.

## Credits

Inspired by [Browserosaurus](https://github.com/will-stone/browserosaurus).

## License

[MIT](LICENSE)
