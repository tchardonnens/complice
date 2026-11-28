# Instructions for coding agents

## Every change gets a changelog entry and a version bump

Complice uses semantic versioning (major.minor.patch). It is still before 0.1.0, so every change is a patch: 0.0.43, then 0.0.44, and so on. Move to a minor or major version only when the owner asks.

In the same commit as each change:

1. Add an entry at the top of `app/Shared/Changelog.swift`, with the next version, today's date, and one or more notes.
   - Write each note for the people who use the app: what they can now do or will notice. Leave out code names and implementation details.
   - For a server-only change, start the note with "Server:".
2. Set `MARKETING_VERSION` in `app/project.yml` to the same version.

`ChangelogTests` fails when the app's version and the newest changelog entry differ. Run it before you commit:

```sh
cd app && xcodegen generate && xcodebuild test -project Complice.xcodeproj -scheme Complice \
  -destination 'platform=iOS Simulator,name=iPhone 16e' CODE_SIGNING_ALLOWED=NO -only-testing:CompliceTests/ChangelogTests
```

The app shows the changelog in Settings › What's New. `tools/testflight.sh` sets the build number for each upload, so don't change it.

## Every change works with older and newer versions

The two phones of a couple update at different times, and the server deploys on its own. So every
change must work in each of these combinations, or at least fail gracefully:

- my new app with my partner's older app, and the other way round;
- a new app with an older server (the app may ship before the server is deployed);
- an older app with a new server;
- a new app reading what an older build saved on the phone, and an older build reading what a newer one saved (TestFlight lets people go back to an earlier build).

**Failing gracefully** means the older side skips what it doesn't understand, and nothing breaks: no
error banner, no crash, no stuck queue, no lost message. When a feature needs both phones on the new
version, the new phone says so in plain words (for example "Bella needs to update Complice to see
reactions") instead of failing. The changelog note says so too: "Your partner needs this version to …".

Rules for each place where versions meet:

- **Encrypted payloads** (`Payload` in `Shared/Signal/SecureChannel.swift`): add new cases; never rename or remove a case or one of its fields. An older build can't decode an unknown case and drops it, so a new case must be harmless when it is dropped. If the sender needs to know the partner understood, wait for a sign from the partner's phone first, as `partnerSendsReceipts` does.
- **Codable types that travel or are saved** (`ChatMessage`, `Mood`, `Conversation`, the state files): a new property is an optional (`var x: T? = nil`). A default value is not enough: the decoder Swift generates ignores defaults, so `var play = false` fails to decode when the key is missing. Never rename a key, change its type or meaning, or make an optional property required.
- **Server API** (`server/src/main.rs`, `Shared/Shared.swift`): add routes and optional fields; never remove or rename a route or field, and never change a status code or the meaning of a response that an older app relies on. A new request field is optional, and leaving it out keeps the old behavior. When the app calls a new route, it treats a 404 from an older server as "not available yet", not as an error.
- **WebSocket frames and push payloads**: an app ignores a frame or key it doesn't know. Add new ones; don't change what existing ones mean.
- **Removing old support**: only once no build still in use needs it. Until then, mark the compatibility code with `shortcut: <what it's for>, remove once both phones run <version>`.

Before you commit, check your change against each combination above. In the commit message, say how an older app or server behaves with it.
