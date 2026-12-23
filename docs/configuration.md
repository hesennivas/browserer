# Configuration

browserer creates a commented template at `~/.config/browserer/config.toml` on first launch if the file is missing. When browserer runs with a nonempty `XDG_CONFIG_HOME`, it uses `$XDG_CONFIG_HOME/browserer/config.toml` instead. Settings shows the active path under **Configuration File**.

| Key | Default | Effect |
| --- | --- | --- |
| `general.picker_style` | `"list"` | Show the picker as a list, or use `"donut"` for a ring of browsers around the pointer. See [Donut](#donut). |
| `general.picker_position` | `"cursor"` | Place the list at the pointer or use `"center"` for the center of the screen. The donut is always around the pointer. |
| `general.show_menu_bar_icon` | `true` | Show the menu bar icon. |
| `general.strip_tracking_params` | `true` | Remove known tracking parameters and unwrap known redirects locally. |
| `general.unshorten_links` | `true` | Expand known short links after the picker opens. |
| `general.launch_at_login` | `false` | Register browserer as a login item. |
| `general.force_picker_modifier` | `"option"` | Bypass routing when held as the link arrives. Also accepts `"shift"`, `"control"`, `"command"`, `"fn"`, or `"none"` to disable the override. |
| `general.native_app_handoff` | `true` | Try built-in native app hand-off after user rules. |
| `updates.check_automatically` | `true` | Check for a new version once a day. |
| `updates.install_automatically` | `false` | Download updates in the background and install them while browserer is idle. Has no effect while `updates.check_automatically` is `false`. |
| `hotkeys` | Empty table | Map quoted target IDs to single ASCII letters or digits `1` through `9`. browserer assigns available keys automatically to remaining targets. |
| `targets.order` | `[]` | List target IDs to show first, in the given order. Other targets follow in their default order. |
| `targets.hidden` | `[]` | Hide these target IDs from the list while it shows every browser. Rules can still open them. |
| `targets.only_selected` | `false` | Show only the `targets.selected` browsers in the list. The donut always does. |
| `targets.selected` | `[]` | Target IDs selected for the picker, shown in `targets.order`. While empty, the picker starts with the first four well-known browsers, or the first eight that are left if you hid some. |
| `targets.app_folders` | `[]` | Scan additional folders for apps. A leading `~/` expands to your home folder. |
| `targets.browser_profiles` | `false` | List each profile of supported Chromium-family and Firefox-family browsers as its own target. Allow browserer for each browser in Files & Folders. |
| `rules` | `[]` | User routing rules. Add one `[[rules]]` block per rule. |

A target ID is a bundle ID such as `com.apple.Safari` or a bundle ID with a profile such as `com.google.Chrome::Profile 1`. Chromium profile IDs are directory names. Firefox profile IDs are profile names. For example, add this override under `[hotkeys]`.

```toml
[hotkeys]
"com.apple.Safari" = "s"
```

## Donut

With `general.picker_style = "donut"`, a link opens a ring of browsers around the pointer. The first browser is at the top and the others follow clockwise, in `targets.order`.

Move toward a browser to open the link there, without a click. Moving across the ring opens at once. Stopping on a browser opens it after 0.12 seconds, and moving back to the middle before that opens nothing. Hotkeys, the arrow keys with Return, and ⌘C work as in the list. Click the middle or press Esc to skip the link.

Press Option, Shift or Command after the donut appears, then move, to open a private window, open in the background, or always open the site there. A key still held from clicking the link does not count until you release it.

Private windows work in Chrome, Helium, Brave, Edge, Vivaldi, Firefox and browsers based on Firefox. Safari, Arc, Dia, Opera and Ardia give other apps no dependable way to open one. They fade while Option is held, in the list too, and choosing one keeps the link instead of opening it in a normal window.

Next to a screen edge, where the ring does not fit around the pointer, the pointer moves to the center of the ring. When several links arrive together, the ring for the next link follows the pointer until it rests.

## Routing rules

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

A path prefix can further narrow any rule with a host. Within a tier, browserer prefers the longest path prefix, then the host pattern with the most labels, then the earliest rule in the file. Rules with no conditions, unusable host patterns, or no available app are skipped. If no rule matches, browserer tries enabled native app hand-offs and then shows the picker. The ⌘⏎ shortcut appends a host-only rule when the URL has a host and the file can be saved.

## Live reload and recovery

browserer watches the file and reloads saves automatically, with a 150 ms debounce. Missing keys use their defaults, and unknown keys are ignored. On a syntax or type error, browserer keeps the last valid settings in memory, or starts with defaults if it has never loaded a valid file. The menu bar and Settings show the error. Fix and save the file to restore normal editing. Settings refuses to overwrite an invalid file. Settings saves rewrite the file in a standard layout and can remove comments and unknown keys.

## Updates

browserer updates itself with [Sparkle](https://sparkle-project.org). The update check downloads a small feed from the project's latest GitHub release. The request carries the user agent `browserer/<version> Sparkle/<version>` and nothing else about your Mac. Each update is a ZIP that must carry a valid EdDSA signature from the project's release key, in a feed signed with the same key, and the new app must also pass macOS code signing checks. browserer never installs an older version.

A check started from **Check for Updates...** in the menu, or **Check Now** in Settings, shows its result in a window. Automatic checks never open a window while the menu bar icon is shown. Instead, a found update puts a dot on the icon and an **Update Available...** item at the top of the menu. With the icon hidden, the window opens instead, but never while browserer is in use.

With `install_automatically`, the update downloads in the background and installs when browserer quits, or earlier once browserer is idle. Idle means no link in the picker or waiting, no open menu or Settings window, and no keyboard or pointer input for two minutes. browserer then quits, installs and relaunches within a few seconds. Until then the menu offers **Install Update and Relaunch**.

The update window's **Automatically download and install updates in the future** checkbox sets `install_automatically` in this file, so Settings and the file always agree.

## Short-link expansion

After the picker opens, browserer can expand an HTTP or HTTPS link with a non-root path on one of these exact hosts.

```text
bit.ly bitly.com j.mp t.co tinyurl.com ow.ly buff.ly lnkd.in rebrand.ly
is.gd v.gd cutt.ly t.ly tiny.cc rb.gy s.id shorturl.at goo.gl amzn.to
amzn.eu a.co g.co fb.me wp.me ift.tt dlvr.it bl.ink short.io dub.sh
dub.co clck.ru spoti.fi apple.co aka.ms nyti.ms wapo.st trib.al shr.lc
tr.im x.co
```

browserer sends an HTTP `HEAD` request to the short URL. It tries one `GET` if `HEAD` fails at the transport level or returns 400, 403, 405, or 501. It stops after receiving the headers. Requests use an ephemeral session with no cookies or cache and the user agent `Browserer/1.0`.

browserer reads `Location` headers from 301, 302, 303, 307, and 308 responses and follows up to five redirects. It sends HTTP requests only to the listed hosts. It checks destination addresses, using DNS when needed. The first validated destination outside the list is used without making an HTTP request to it. The entire expansion has an 800 ms budget. If time runs out, the picker can use the last validated URL. If nothing is resolved, it keeps the current URL.

When expansion finishes in time, the picker updates the URL it will open or copy. Routing runs on the cleaned incoming URL before expansion, so directly routed links skip expansion and the expanded URL is never routed a second time.
