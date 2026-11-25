# Complice

Share your mood and view-once photos with your partner; their mood shows on your home screen widget.

## Server (Rust)

```sh
cd server && DEV_PLAINTEXT=1 cargo run   # local, unencrypted; BIND=0.0.0.0:8080, DATA=complice.json
cargo test
```

Every request carries the couple code as `Authorization: Bearer <code>` (16-64 of `A-Z a-z 0-9 - _`); a code holds at most two names.

- `POST /moods` `{"from":"Ana","mood":"🥰","note":"optional"}`
- `GET  /moods?me=Ana` → partner's latest mood or `null`

In production the data file is encrypted with OpenBao transit key `complice` (`BAO_ADDR` set): the server logs in
with its Kubernetes ServiceAccount (role `complice`), and refuses to start if it can't decrypt.

## Deploy

Push to `main`: CI tests, publishes `ghcr.io/tchardonnens/complice-server:sha-<commit>`, and pins it in
`k8s-cluster/apps/complice.yaml`; Flux rolls it out to https://complice.taild63b70.ts.net (tailnet-only: both phones need Tailscale on).
OpenBao setup (transit key, policy, role) is in `k8s-cluster/openbao/README-bootstrap.md`.

## iPhone app

```sh
xcodegen generate && open Complice.xcodeproj
```

In Settings, one of you taps **Generate a new code** and sends it to the other; both enter it with your own name.
Then long-press the home screen → add the **Complice** widget (also available as a lock screen circle).
