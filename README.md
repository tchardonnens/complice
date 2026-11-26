# Complice

Share your mood and view-once photos with your partner; their mood shows on your home screen widget.

Licensed under the GNU AGPL v3 (see `LICENSE`), because it links Signal's libsignal.

## End-to-end encryption

Moods and photos are encrypted on the phones with the Signal Protocol, using Signal's
[libsignal](https://github.com/signalapp/libsignal) (PQXDH key agreement and the Double Ratchet).
The server relays and stores ciphertext it cannot read.

- Each phone publishes its public keys to the server's key directory (`/keys`): identity, a signed
  prekey, a post-quantum Kyber prekey, and one-time prekeys that the app tops up.
- Moods and photo keys travel as Signal messages through a per-person queue (`/inbox`), kept until
  the recipient acknowledges them, since the ratchet can't skip a lost message.
- A photo is encrypted with its own AES-256-GCM key. The key goes through Signal first, then the
  sealed photo is uploaded under the same id (`e2e=true`); the server stores and returns it as-is.
- The ratchet state is one file in the app group (`Shared/Signal`), protected by iOS data protection.
  The app, share extension and widget each take a file lock before touching it.
- If the partner's identity key changes (reinstall, new phone), nothing is sent or decrypted until
  the user compares the new safety number (Settings › Safety Number) and accepts it.

The server still sees metadata: who sent something to whom and when, Play Mood state, and save
requests. Photos sent before end-to-end encryption are still sealed with OpenBao transit until opened.

## Server (Rust)

```sh
cd server && DEV_PLAINTEXT=1 cargo run   # local, unencrypted at rest; BIND=0.0.0.0:8080, DATA=complice.json
cargo test
```

Every request carries the couple code as `Authorization: Bearer <code>` (16-64 of `A-Z a-z 0-9 - _`); a code holds at
most two names. In production the data file is encrypted with OpenBao transit key `complice` (`BAO_ADDR` set).

## Deploy

Build the image on the Mac, load it into k3s, and pin it in `k8s-cluster/apps/complice.yaml`; Flux rolls it out to
https://complice.thomascdnns.com (public, behind Cloudflare). Production runs with `SIGNUPS=closed`: only couple codes
already on the server are answered, so nobody else can store files there. To let a new couple join, set
`SIGNUPS=open` until both phones have connected, then close it again.

```sh
T=sha-$(git log -1 --format=%h --abbrev=7 -- server)
docker buildx build --platform linux/amd64 --load -t ghcr.io/tchardonnens/complice-server:$T server
docker save ghcr.io/tchardonnens/complice-server:$T | ssh vps sudo k3s ctr images import -
```

OpenBao setup (transit key, policy, role, APNs key) is in `k8s-cluster/openbao/README-bootstrap.md`.

## iPhone app

```sh
xcodegen generate && open Complice.xcodeproj
tools/testflight.sh                      # archive and upload to TestFlight
```

Icons are [Phosphor](https://phosphoricons.com) (MIT), copied as 24pt vectors into `Complice/Assets.xcassets/Phosphor`
and used as `Image("ph.<name>")`. To add one, put its name in `tools/phosphor-icons.sh` and run it.

libsignal is pinned to one release in two places that must match: the `LibSignalClient` package in `project.yml`
and the prebuilt `LibSignalFfi` binary (URL and checksum) in `Packages/LibSignalFfi/Package.swift`.

End-to-end tests play both people against a local server:

```sh
(cd server && DEV_PLAINTEXT=1 BIND=127.0.0.1:18400 cargo run) &
TEST_RUNNER_COMPLICE_TEST_SERVER=http://127.0.0.1:18400 xcodebuild test -project Complice.xcodeproj \
  -scheme Complice -destination 'platform=iOS Simulator,name=iPhone 16e' CODE_SIGNING_ALLOWED=NO
```
