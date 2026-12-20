# Browserer - contributor and agent guide

Native macOS (14+) browser picker and link router. Pure Swift, AppKit for the hot path, SwiftUI only in the
separate Settings helper app.

## Layout

- `Sources/BrowsererCore` - pure logic, no AppKit: models, contracts, URL cleaning, routing rules, config,
  queues, history, profile parsers, short-link resolver. Everything here gets unit tests.
- `Sources/BrowsererKit` - AppKit code both apps share: browser discovery with icons and avatars, config
  file actions, the Settings helper's location. No SwiftUI.
- `Sources/Browserer` - the menu bar agent: Apple Event interception, launching, picker panel, menu bar,
  launch at login. AppKit only: it must never import or link SwiftUI.
- `Sources/BrowsererSettings` - the SwiftUI Settings window, shipped as
  `Browserer.app/Contents/Helpers/Browserer Settings.app` and launched on demand from the menu bar. It
  shares only config.toml with the app: it writes the file and the app reloads it through its watcher.
- `Tests/BrowsererCoreTests` - Swift Testing (`import Testing`) suites for `BrowsererCore`.
- `Config/` - `Info.plist`, `Settings-Info.plist` (the helper) and entitlements used by `scripts/build-app.sh`.
- `Resources/` - files copied verbatim into `Contents/Resources` (app icon, etc.). Do not use SwiftPM resources.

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
- No third-party dependencies without a strong reason; keep the bundle under 5.5 MB (5,512,000 bytes).
- Memory is physical footprint (`footprint`, Activity Monitor's "Memory"), not RSS, which mostly counts
  shared framework pages: under 20 MiB idle after launch, and under 30 MiB idle a minute after
  representative use (picker summons, menus, Recent Links).
- Text: never use the em dash character; use a plain `-`.
- Commits: one lowercase line in imperative mood, no trailing period, no conventional-commit prefixes,
  no co-author or tool attribution lines, no mention of AI assistants or vendors in commits or files.
