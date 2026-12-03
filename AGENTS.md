# Repository Guidelines

## Project Structure

Infinite Remote is a Swift 6 macOS app targeting macOS 14 and later.

- `Sources/RemoteCore/` holds Foundation-only configuration, input state, and media grid logic.
- `Sources/RemoteDesk/` contains the SwiftUI and AppKit app, HID monitoring, system actions, and Codex dictation. Its `Resources/` directory holds asset catalogs and remote model packages. Use `RemoteModels/xiaomi-2-pro/` within that directory as the model package reference.
- `Tests/RemoteCoreTests/` and `Tests/RemoteDeskTests/` mirror the SwiftPM targets. See `docs/` for platform and device guides, `designs/` for prototypes and icon sources, and `scripts/` for app packaging.

## Build, Test, and Run

Use Xcode or Command Line Tools with Swift 6. Run these commands from the repository root.

- `swift build` compiles the debug targets.
- `swift test` runs both test targets. Use `swift test --filter RemoteDeskTests` for app tests.
- `./scripts/build-app.sh` builds, signs, and verifies the release app in `dist/`.
- `open "dist/Infinite Remote.app"` launches the packaged app for desktop checks.

For macOS delivery, follow the [Infinite Remote release skill](.agents/skills/infinite-remote-release/SKILL.md). For GitHub and Sparkle, use `bash scripts/package-public-dmg.sh <full release commit SHA>`: the clean local HEAD and live GitHub `main` must match the reviewed commit, and the command builds from a fresh export of that commit. For local testing, build first, then use `./scripts/package-dmg.sh "dist/Infinite Remote.app"` or `./scripts/package-release.sh` for a ZIP. Open the mounted DMG in Finder and verify the lavender background, animated right arrow, app on the left, and shortcut to `/Applications` on the right.

Keep only one Infinite Remote instance running for local previews. Before opening a newly built app, identify any running copies by their bundle paths, quit the older copies normally, and verify that only the latest build is running after launch. If the latest build is already running, bring it forward instead of opening another copy. Debug builds enforce one running instance per macOS user, including launches from different build paths.

## Local installation and updates

- Except for isolated development and debugging, install, reinstall and update only builds signed with Developer ID Application for team `28CG45X4J3` and bundle ID `com.xahacktech.infinite-remote`. Never replace the daily-use installation with a development build.
- Before installation, run `bash scripts/verify-app-identity.sh --official "$candidate" "$installed"` with the two bundle paths. Omit the installed path for a first installation. Stop on failure. Quit normally, replace in place, then verify the installed signature and launch.
- Do not back up or retain the old application bundle. Preserve user documents, settings, application data and privacy grants. Never run a first-run reset or `tccutil reset` during routine installation or updates.

For repeated hardware testing, use a consistent `REMOTEDESK_SIGNING_IDENTITY` to retain macOS privacy grants across rebuilds. HID listening requires Input Monitoring. System shortcuts and accessibility-driven actions require Accessibility access.

## Coding Style

Use four-space indentation, UpperCamelCase types, and lowerCamelCase properties and methods. Keep AppKit, SwiftUI, and IOKit dependencies in `RemoteDesk`. Reuse shared views and handle page layout in their containers. Preserve shared components’ fields, layout, and behavior unless the change explicitly calls for updating their contract.

## Testing

Use Swift Testing with `@Test`, `#expect`, and descriptive names such as `heldKeysDoNotRetriggerAndReleasesKeepThePressedValue`. Mark tests that interact with main-actor app state `@MainActor`. Cover changed input and configuration behavior in the owning target, including migration when persisted data changes. For HID changes, also verify the affected press and release behavior with a paired remote.

## Commits and Pull Requests

Use short imperative commit subjects, following examples such as “Add remote model packages and refine remote interactions.” In pull requests, describe the behavior change, link related issues when available, and list automated and manual checks performed. Include screenshots for visible changes.
