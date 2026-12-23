# Browserer - contributor and agent guide

Native macOS (14+) browser picker and link router. Pure Swift, AppKit for the hot path, SwiftUI only in the
separate Settings helper app.

## Layout

- `Sources/BrowsererCore` - pure logic, no AppKit: models, contracts, URL cleaning, routing rules, config,
  queues, history, profile parsers, short-link resolver. Everything here gets unit tests.
- `Sources/BrowsererKit` - AppKit code both apps share: browser discovery with icons and avatars, config
  file actions, the Settings helper's location. No SwiftUI.
- `Sources/Browserer` - the menu bar agent: Apple Event interception, launching, picker panel, menu bar,
  launch at login, the update controller. AppKit only: it must never import or link SwiftUI or Sparkle.
  `PickerController` owns the picker's panel; each picker style is a `PickerContent` (list, donut).
- `Sources/BrowsererUpdates` - Sparkle behind the `BRUpdater` protocol, built as
  `Contents/Frameworks/libBrowsererUpdates.dylib`. The app loads it with dlopen after launch, so loading
  Sparkle never delays a picker. `Sources/BrowsererUpdateInterface` holds the Objective-C protocols
  between the two. Keep decisions (when to remind, install, ask) in the app's `UpdateController`.
- `Sources/BrowsererSettings` - the SwiftUI Settings window, shipped as
  `Browserer.app/Contents/Helpers/Browserer Settings.app` and launched on demand from the menu bar. It
  shares only config.toml with the app: it writes the file and the app reloads it through its watcher.
- `Tests/BrowsererCoreTests` - Swift Testing (`import Testing`) suites for `BrowsererCore`.
- `Config/` - `Info.plist`, `Settings-Info.plist` (the helper) and entitlements used by `scripts/build-app.sh`.
- `Resources/` - files copied verbatim into `Contents/Resources` (app icon, etc.). Do not use SwiftPM resources.
- `site/` - the static landing page at browserer.hesennivas.com. No build step: Railway serves the folder as is
  and deploys it from `develop` only when files under `site/` change. CI and the release workflow skip
  site-only changes.

`Sources/BrowsererCore/Core/Contracts.swift` defines the seams between the link pipeline and the AppKit
components. Change a contract only when necessary and update every conformer in the same change.

## Commands

- `make build` / `swift build` - debug build
- `make test` / `swift test` - unit tests
- `make app` - universal release `build/Browserer.app` with the helper, stripped and ad-hoc signed;
  symbols go to `build/dSYMs/`. `CONFIG=debug ./scripts/build-app.sh` keeps symbols and debug-only hooks
- `make install` - build and replace `/Applications/Browserer.app`, register with LaunchServices
- `make run` - install and launch

## Rules

- Swift 6 language mode, strict concurrency. UI and pipeline types are `@MainActor`.
- Hot path (link received -> picker visible) does no disk I/O and no blocking network calls; budget 16 ms.
- Liquid Glass on macOS 26 and later, the popover material before that. Picker backgrounds go through
  `PickerSurfaceView`, their previews in Settings through `pickerSurface(in:)`, and both take their
  tint from `PickerGlass`, which keeps glass light or dark with the theme whatever is behind it. The
  system only uses the design for binaries that record SDK 26 or later: `build-app.sh` sets that and
  `check-app.sh` checks it.
- No third-party dependencies without a strong reason; Sparkle is the one exception. Keep the bundle
  under 10 MB (10,000,000 bytes, as CI measures it), about 2.3 MB of which is the updater.
- Updates never interrupt: no update window while the menu bar icon can show a reminder, and no silent
  install while a link, the menu or Settings is in use (`UpdateInstallReadiness`).
- Memory is physical footprint (`footprint`, Activity Monitor's "Memory"), not RSS, which mostly counts
  shared framework pages: under 20 MiB idle after launch, and under 30 MiB idle a minute after
  representative use (picker summons, menus, Recent Links).
- Text: never use the em dash character; use a plain `-`.
- Commits: one lowercase line in imperative mood, no trailing period, no conventional-commit prefixes,
  no co-author or tool attribution lines, no mention of AI assistants or vendors in commits or files.
