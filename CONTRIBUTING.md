# Contributing to browserer

Use Xcode 26 or later, whose SDK has Liquid Glass. The app itself runs on macOS 14 and later. Run `make build` and `make test` from the repository root. Open pull requests against `develop`. The `deploy` branch is release-only.

## Layout

| Path | Role |
| --- | --- |
| [Sources/BrowsererCore](Sources/BrowsererCore) | Pure Swift models, configuration, routing, queues, URL processing, and profile parsers. |
| [Sources/BrowsererKit](Sources/BrowsererKit) | Shared AppKit browser discovery, icons, and configuration file actions. |
| [Sources/Browserer](Sources/Browserer) | AppKit menu bar agent, link interception, launching, picker, and update controller. |
| [Sources/BrowsererUpdates](Sources/BrowsererUpdates) | Sparkle behind the `BRUpdater` protocol from [Sources/BrowsererUpdateInterface](Sources/BrowsererUpdateInterface). The app loads this library after launch. |
| [Sources/BrowsererSettings](Sources/BrowsererSettings) | Separate SwiftUI Settings helper bundled inside browserer and launched on demand. It shares configuration with the agent through `config.toml`. |
| [Tests/BrowsererCoreTests](Tests/BrowsererCoreTests) | Swift Testing suites for BrowsererCore. |
| [Config](Config), [Resources](Resources), [scripts](scripts) | Bundle metadata, entitlements, resources, and app build and install scripts. |

## Commands

- `make build` or `swift build` builds in debug mode.
- `make test` or `swift test` runs the unit tests.
- `make app` builds the stripped, ad-hoc signed universal `build/Browserer.app` and saves symbols in `build/dSYMs/`. Use `CONFIG=debug ./scripts/build-app.sh` for symbols in the executable and debug-only hooks.
- `scripts/release.sh --dry-run` builds and verifies local release files under `build/release/`. Open the DMG directly in Finder to check the puzzle background, icon placement and filename contrast.
- `make install` builds and replaces `/Applications/Browserer.app` and registers it with LaunchServices. `make run` installs and launches it.
- `scripts/rehearse-update.sh` installs an older build in `/Applications` and serves a signed local feed that offers a newer one. Use it to try an in-app update before publishing. Run `make install` afterwards.
- `make clean` deletes generated build output.

## DMG layout

[background.swift](packaging/dmg/background.swift) draws the grid at 1x and 2x during packaging. Finder supplies both draggable icons and their labels. Keep their centers aligned to the grid when changing the artwork. If the window size or icon positions change, edit [layout.py](packaging/dmg/layout.py) and regenerate `packaging/dmg/FinderLayout` with the versions listed in that script. Normal builds use the checked-in layout and require no Python packages.

## Engineering guidelines

- Use Swift 6 strict concurrency. UI and pipeline types are `@MainActor`. Keep BrowsererCore free of AppKit and keep SwiftUI in the Settings helper.
- Unit-test BrowsererCore with Swift Testing (`import Testing`). Change a pipeline contract only when necessary and update every conformer in the same change. [Contracts.swift](Sources/BrowsererCore/Core/Contracts.swift)
- Keep the link-to-picker path within 16 ms, with no disk I/O or blocking network calls.
- Keep idle physical memory footprint under 20 MiB after launch and under 30 MiB one minute after representative use, including picker summons, menus, and Recent Links. Measure with `footprint` or the Memory column in Activity Monitor.
- Keep the app bundle under 10 MB (10,000,000 bytes, as CI measures it). Add a third-party dependency only with a strong reason. Sparkle, the updater, is the one exception, and the app loads it only after launch. Place bundled resources in `Resources/` so the build script copies them into the app bundle.
- Use a plain hyphen for dashes in prose. Write commit messages as one lowercase imperative line, without a trailing period, conventional-commit prefix, or attribution. For example, `document picker shortcuts`.
