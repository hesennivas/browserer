# Browserer - contributor and agent guide

Native macOS (14+) browser picker and link router. Pure Swift, AppKit for the hot path, SwiftUI only for Settings.

## Layout

- `Sources/BrowsererCore` - pure logic, no AppKit: models, contracts, URL cleaning, routing rules, config,
  queues, history, profile parsers, short-link resolver. Everything here gets unit tests.
- `Sources/Browserer` - the app: Apple Event interception, browser discovery, launching, picker panel,
  menu bar, settings. Depends on `BrowsererCore`.
- `Tests/BrowsererCoreTests` - Swift Testing (`import Testing`) suites for `BrowsererCore`.
- `Config/` - `Info.plist` and entitlements used by `scripts/build-app.sh`.
- `Resources/` - files copied verbatim into `Contents/Resources` (app icon, etc.). Do not use SwiftPM resources.

`Sources/BrowsererCore/Core/Contracts.swift` defines the seams between the link pipeline and the AppKit
components. Change a contract only when necessary and update every conformer in the same change.

## Commands

- `make build` / `swift build` - debug build
- `make test` / `swift test` - unit tests
- `make app` - universal release `build/Browserer.app`, ad-hoc signed
- `make install` - build and replace `/Applications/Browserer.app`, register with LaunchServices
- `make run` - install and launch

## Rules

- Swift 6 language mode, strict concurrency. UI and pipeline types are `@MainActor`.
- Hot path (link received -> picker visible) does no disk I/O and no blocking network calls; budget 16 ms.
- No third-party dependencies without a strong reason; keep the bundle under 5 MB and idle RSS under 20 MB.
- Text: never use the em dash character; use a plain `-`.
- Commits: one lowercase line in imperative mood, no trailing period, no conventional-commit prefixes,
  no co-author or tool attribution lines, no mention of AI assistants or vendors in commits or files.
