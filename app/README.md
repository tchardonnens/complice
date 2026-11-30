# Complice for iPhone

SwiftUI app, home screen widget and share extension. The Xcode project is generated from `project.yml`.

```sh
cd app
xcodegen generate && open Complice.xcodeproj
tools/testflight.sh   # archive and upload to TestFlight with the Apple account signed in to Xcode
```

Versions are semantic (major.minor.patch). For a release, add an entry at the top of `Shared/Changelog.swift` (the app shows it in Settings › What's New) and set `MARKETING_VERSION` in `project.yml` to match; `ChangelogTests` fails when they differ. The build number is set per upload.

| Folder | Contents |
| --- | --- |
| `Complice/` | The app: Mood and Chat tabs, settings. |
| `CompliceWidget/` | The widget showing your partner's mood. |
| `CompliceShare/` | Share extension for sending a photo from other apps. |
| `Core/` | The app's model and the little that differs between iPhone and Mac, for both apps. |
| `Shared/` | Code all three use: the API client, settings, and `Signal/` (end-to-end encryption). |
| `CompliceTests/` | End-to-end tests and the simulator seeding helper. |
| `Packages/LibSignalFfi/` | The prebuilt libsignal binary. |
| `tools/` | TestFlight upload, Phosphor icon import, app icon generator. |

The app talks to `https://complice.thomascdnns.com` by default; Settings › Server changes it.

## Encryption state

The Signal ratchet state is one file in the app group, protected by iOS data protection. The app, widget and
share extension each take a file lock before touching it. If the partner's identity key changes (reinstall,
new phone), nothing is sent or decrypted until the user compares the new safety number
(Settings › Safety Number) and accepts it.

## libsignal version

libsignal is pinned to one release in two places that must match: the `LibSignalClient` package in
`project.yml`, and the `LibSignalFfi` binary (URL and checksum) in `Packages/LibSignalFfi/Package.swift`.

## Icons

Icons are [Phosphor](https://phosphoricons.com) (MIT), copied as 24pt vectors into
`Complice/Assets.xcassets/Phosphor` and used as `Image("ph.<name>")`. To add one, put its name in
`tools/phosphor-icons.sh` and run it.

## Tests

The end-to-end tests play both people against a local server:

```sh
(cd ../server && BIND=127.0.0.1:18400 cargo run) &
TEST_RUNNER_COMPLICE_TEST_SERVER=http://127.0.0.1:18400 xcodebuild test -project Complice.xcodeproj \
  -scheme Complice -destination 'platform=iOS Simulator,name=iPhone 16e' CODE_SIGNING_ALLOWED=NO
```
