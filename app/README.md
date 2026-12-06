# Complice for iPhone and Mac

SwiftUI app, home screen widget and share extension, and a native Mac app. The Xcode project is generated from `project.yml`.

```sh
cd app
xcodegen generate && open Complice.xcodeproj
tools/testflight.sh   # archive and upload to TestFlight with the Apple account signed in to Xcode
```

Versions are semantic (major.minor.patch). For a release, add an entry at the top of `Shared/Changelog.swift` (the app shows it in Settings › What's New) and set `MARKETING_VERSION` in `project.yml` to match; `ChangelogTests` fails when they differ. The build number is set per upload.

| Folder | Contents |
| --- | --- |
| `Complice/` | The app: Mood and Chat tabs, settings. |
| `CompliceMac/` | The Mac app: one window with a sidebar, menu commands, the menu bar mood, linking to the iPhone. |
| `CompliceWidget/` | The widget showing your partner's mood. |
| `CompliceShare/` | Share extension for sending a photo from other apps. |
| `Core/` | The app's model and the little that differs between iPhone and Mac, for both apps. |
| `Shared/` | Code all three use: the API client, settings, and `Signal/` (end-to-end encryption). |
| `CompliceTests/` | End-to-end tests and the simulator seeding helper. |
| `Packages/LibSignalFfi/` | The prebuilt libsignal binary. |
| `tools/` | TestFlight upload, Phosphor icon import, app icon generator, the App Review demo partner (`demo-partner.sh`), and App Store screenshots and preview (`store-shots.sh`, `store-frames.sh`, `store-preview.sh`). |
| `store/` | The App Store listing: texts, privacy answers, review notes. |

The app talks to `https://complice.thomascdnns.com` by default; Settings › Server changes it.

## The Mac app

The Mac links to your iPhone as a second device, like Signal Desktop: it shows a QR code, the
iPhone's Camera opens it in Complice, and the iPhone hands the Mac its identity key (sealed to a key
in the QR code), so the partner's safety number doesn't change. From then on every message is
encrypted for each device of both people (`SecureChannel.send`).

Signal publishes libsignal prebuilt for iOS only, so build it for the Mac once:

```sh
brew install protobuf cmake       # and Rust from https://rustup.rs
tools/build-libsignal-mac.sh      # into Packages/LibSignalFfiMac/LibSignalFfi.xcframework
xcodegen generate && open Complice.xcodeproj   # then run the CompliceMac scheme
```

Until it's built, the iPhone app builds as usual and the Mac scheme stops with a message saying so.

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
