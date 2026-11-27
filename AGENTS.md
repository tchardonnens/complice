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
