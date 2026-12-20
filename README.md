# Browserer

Browserer is a native macOS browser picker and link router. Set it as your default browser to choose where each link opens, or use rules to send links straight to a browser, profile, or native app. Its prewarmed AppKit picker is designed to appear within one frame (16 ms) and keep idle memory use low. On cold launch, the first link can wait up to 150 ms for browser discovery.

Inspired by [Browserosaurus](https://github.com/will-stone/browserosaurus).

<!-- Demo GIF goes here after recording at docs/demo.gif. -->

## Install

Browserer requires macOS 14 or later and supports Apple silicon and Intel Macs.

Install a published release with Homebrew.

```sh
brew install --cask hesennivas/tap/browserer
```

You can also download the notarized `.dmg` from [GitHub Releases](https://github.com/hesennivas/browserer/releases), open it, and drag Browserer to Applications. Releases use names like `0.0.1-<UTC timestamp>`.

Open Browserer. In **System Settings > Desktop & Dock > Default web browser**, select **Browserer**. In the menu bar menu, **Make Browserer the Default Browser...** prompts for the change and **Open Default Browser Settings...** takes you to System Settings.

## Features

- **Browsers and profiles.** Browserer finds installed browsers and lists each one once. Turn on **List each browser profile separately** in Settings > Browsers (`targets.browser_profiles`) to read profiles from supported Chromium-family and Firefox-family browsers. A browser with two or more discovered profiles then gets a picker row per profile. With zero or one, it gets a single browser row. Reading profiles means reading other browsers' data, which macOS blocks until you allow it: in **System Settings > Privacy & Security > Files & Folders**, expand Browserer and turn on each browser. Settings > Browsers names any browser macOS is still blocking. Rules that name a profile open it whether or not this is on.
- **Keyboard picker.** Open a target with its hotkey, move through the list with the arrow keys, or type to fuzzy-filter by target name. See [Keyboard shortcuts](#keyboard-shortcuts).
- **Burst queue.** When several links need the picker, the `+N` badge counts the links waiting behind the current one. Browserer prompts in arrival order. Switching away or clicking outside during a burst pauses it and keeps all remaining links. Choose **Resume Pending Links** in the menu bar or open another link that needs the picker to resume. The queue holds up to 50 waiting links and drops the oldest waiting link on overflow. Duplicate URLs received less than a second apart are suppressed.
- **Recent Links.** Reopen a link in its previous target from the menu bar. The menu holds up to 20 entries for the current session. Choose **Clear** to empty it.
- **Routing and native apps.** [Routing rules](#routing-rules) match the source app, host, or path. If no user rule matches, built-in hand-off can open supported Zoom, Figma, Linear, Spotify, and Slack links in their installed apps. Hold Option while clicking a link to bypass both by default.
- **Tracking cleanup.** Browserer removes known tracking query parameters such as `utm_source`, `fbclid`, and `gclid` and unwraps known redirect URLs locally. Turn off `strip_tracking_params` to disable both.
- **Short links.** Browserer can [expand known short links](#short-link-expansion) in the background while you choose a target.
- **Anti-phishing URL bar.** The picker emphasizes the registrable domain, shows internationalized hostnames in punycode, and flags plain HTTP and credentials embedded in a URL. It masks passwords in the display.
- **Launch at login.** Enable **Open at login** in Settings. If macOS requires approval, choose **Allow Browserer to Open at Login...** in the menu bar menu to open Login Items.
- **Settings.** Open **Settings...** in the menu bar to change general options, reorder or hide targets, assign hotkeys, and manage or test rules. The separate Settings app saves to [`config.toml`](#configuration). If the icon is hidden, reopen Browserer from Finder or Spotlight to reach its menu.

## Keyboard shortcuts

| Shortcut | Effect |
| --- | --- |
| Target hotkey | Open that target while the filter is empty. |
| Up / Down | Move the selection. |
| Return / Enter | Open the selected target. |
| Type a printable character | Start or extend the fuzzy filter. With an empty filter, assigned hotkeys open their targets first. |
| Backspace / Option-Backspace | Delete the last filter character or clear the whole filter. |
| Shift + hotkey or Return | Request a background open. |
| Option + hotkey or Return | Request a private window where supported. A browser without private-window support opens normally. |
| Shift + Option + hotkey or Return | Request both background and private opening. |
| ⌘C | Copy the current URL and advance to the next link, if any. |
| Esc | Clear an active filter, or skip the current link when the filter is empty. |
| ⌘⏎ | Open the selected target and try to append an exact-host rule for it (Always Open Here). Existing rules keep their normal precedence. |

## Configuration

Browserer creates a commented template at `~/.config/browserer/config.toml` on first launch if the file is missing. When Browserer runs with a nonempty `XDG_CONFIG_HOME`, it uses `$XDG_CONFIG_HOME/browserer/config.toml` instead. Settings shows the active path under **Configuration File**.

| Key | Default | Effect |
| --- | --- | --- |
| `general.picker_position` | `"cursor"` | Place the picker at the pointer or use `"center"` for the center of the screen. |
| `general.show_menu_bar_icon` | `true` | Show the menu bar icon. |
| `general.strip_tracking_params` | `true` | Remove known tracking parameters and unwrap known redirects locally. |
| `general.unshorten_links` | `true` | Expand known short links after the picker opens. |
| `general.launch_at_login` | `false` | Register Browserer as a login item. |
| `general.force_picker_modifier` | `"option"` | Bypass routing when held as the link arrives. Also accepts `"shift"`, `"control"`, `"command"`, `"fn"`, or `"none"` to disable the override. |
| `general.native_app_handoff` | `true` | Try built-in native app hand-off after user rules. |
| `hotkeys` | Empty table | Map quoted target IDs to single ASCII letters or digits `1` through `9`. Browserer assigns available keys automatically to remaining targets. |
| `targets.order` | `[]` | List target IDs to show first, in the given order. Other targets follow in their default order. |
| `targets.hidden` | `[]` | Hide these target IDs from the picker. Rules can still open them. |
| `targets.app_folders` | `[]` | Scan additional folders for apps. A leading `~/` expands to your home folder. |
| `targets.browser_profiles` | `false` | List each profile of supported Chromium-family and Firefox-family browsers as its own target. Allow Browserer for each browser in Files & Folders. |
| `rules` | `[]` | User routing rules. Add one `[[rules]]` block per rule. |

A target ID is a bundle ID such as `com.apple.Safari` or a bundle ID with a profile such as `com.google.Chrome::Profile 1`. Chromium profile IDs are directory names. Firefox profile IDs are profile names. For example, add this override under `[hotkeys]`.

```toml
[hotkeys]
"com.apple.Safari" = "s"
```

### Routing rules

Each `[[rules]]` block requires a string `name` and a string `target`. Use one or more optional conditions, `source_app`, `host`, and `path_prefix`, which have no defaults. All supplied nonempty conditions must match.

- `source_app` matches the source app's bundle ID when macOS provides it.
- `host` matches a hostname without a scheme or port. Use `*.example.com` to match both `example.com` and its subdomains.
- `path_prefix` is a case-sensitive prefix of the URL path. Include a trailing slash where needed to distinguish `/docs/` from paths such as `/docs-old`.
- `target` names the app or profile to open. A bundle-only ID opens the app without selecting a profile.

```toml
[[rules]]
name = "GitHub links from Slack in my work profile"
source_app = "com.tinyspeck.slackmacgap"
host = "github.com"
target = "com.google.Chrome::Profile 1"

[[rules]]
name = "Company docs in Safari"
host = "*.example.com"
path_prefix = "/docs/"
target = "com.apple.Safari"
```

With the force-picker modifier held, the picker takes priority. Otherwise, user rules are ranked in this order.

1. Source app and exact host.
2. Source app and wildcard host, or source app and path prefix without a host.
3. Exact host without a source app.
4. Wildcard host without a source app.
5. Source app alone.
6. Path prefix alone.

A path prefix can further narrow any rule with a host. Within a tier, Browserer prefers the longest path prefix, then the host pattern with the most labels, then the earliest rule in the file. Rules with no conditions, unusable host patterns, or no available app are skipped. If no rule matches, Browserer tries enabled native app hand-offs and then shows the picker. The ⌘⏎ shortcut appends a host-only rule when the URL has a host and the file can be saved.

### Live reload and recovery

Browserer watches the file and reloads saves automatically, with a 150 ms debounce. Missing keys use their defaults, and unknown keys are ignored. On a syntax or type error, Browserer keeps the last valid settings in memory, or starts with defaults if it has never loaded a valid file. The menu bar and Settings show the error. Fix and save the file to restore normal editing. Settings refuses to overwrite an invalid file. Settings saves rewrite the file in a standard layout and can remove comments and unknown keys.

## Short-link expansion

After the picker opens, Browserer can expand an HTTP or HTTPS link with a non-root path on one of these exact hosts.

```text
bit.ly bitly.com j.mp t.co tinyurl.com ow.ly buff.ly lnkd.in rebrand.ly
is.gd v.gd cutt.ly t.ly tiny.cc rb.gy s.id shorturl.at goo.gl amzn.to
amzn.eu a.co g.co fb.me wp.me ift.tt dlvr.it bl.ink short.io dub.sh
dub.co clck.ru spoti.fi apple.co aka.ms nyti.ms wapo.st trib.al shr.lc
tr.im x.co
```

Browserer sends an HTTP `HEAD` request to the short URL. It tries one `GET` if `HEAD` fails at the transport level or returns 400, 403, 405, or 501. It stops after receiving the headers. Requests use an ephemeral session with no cookies or cache and the user agent `Browserer/1.0`.

Browserer reads `Location` headers from 301, 302, 303, 307, and 308 responses and follows up to five redirects. It sends HTTP requests only to the listed hosts. It checks destination addresses, using DNS when needed. The first validated destination outside the list is used without making an HTTP request to it. The entire expansion has an 800 ms budget. If time runs out, the picker can use the last validated URL. If nothing is resolved, it keeps the current URL.

When expansion finishes in time, the picker updates the URL it will open or copy. Routing runs on the cleaned incoming URL before expansion, so directly routed links skip expansion and the expanded URL is never routed a second time.

## Privacy

Browserer sends no telemetry. [Short-link expansion](#short-link-expansion) is its only network activity. Disable it in Settings or set `unshorten_links = false` under `[general]`.

Browserer keeps settings and rules in the local TOML file, including hosts saved with ⌘⏎. The Settings helper remembers its last tab in macOS app preferences. macOS manages the default browser and login item registrations. When `targets.browser_profiles` is on, Browserer reads local browser profile metadata for discovery. Browserer keeps the queue and Recent Links in memory. Links opened with the private-window modifier are excluded from Recent Links. The macOS clipboard receives the current URL when you use ⌘C, and macOS diagnostic logs may include error details or the host of a rule that failed to save.

## Build from source

Use Xcode with Swift 6 on macOS. Run these commands from the repository root.

| Command | Result |
| --- | --- |
| `make build` | Debug build with SwiftPM. |
| `make test` | Run the Swift Testing suites. |
| `make app` | Build a universal, ad-hoc signed release at `build/Browserer.app` with the Settings helper. Debug symbols go to `build/dSYMs/`. |
| `make install` | Build and replace `/Applications/Browserer.app`, then register it with LaunchServices. |
| `make run` | Install and launch Browserer. |
| `make clean` | Remove local build output. |

See [Contributing](CONTRIBUTING.md) for project layout and engineering budgets.

## License

[MIT](LICENSE)
