# Complice server

Rust (axum) relay for the Complice app: key directory, encrypted message queues, sealed photos,
Play Mood state, push notifications. State is one JSON file plus a folder of photos.

The server holds nothing it can read: messages, moods and photos are encrypted on the phones.
It holds nothing that works as a login either: phones sign requests with keys that never leave
them, and pending codes are stored only as SHA-256.

```sh
cd server
cargo run    # listens on 0.0.0.0:8080, data in ./complice.json and ./photos
cargo test
```

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `BIND` | `0.0.0.0:8080` | Listen address. |
| `DATA` | `complice.json` | The data file. |
| `PHOTOS` | `photos` | Folder for sealed photos. |
| `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_KEY` | unset | The APNs signing key (`APNS_KEY` is the .p8 PEM). Without all three, push notifications are off. |
| `APNS_TOPIC` | `com.tchardonnens.complice` | Push topic: the app's bundle id. |
| `SIGNUPS` | `open` | `closed`: a code the server doesn't know starts nothing. Invites and pending setup codes still work. |

Production runs with `SIGNUPS=closed`, so nobody can start a couple on the public server. To let a new
couple set up, set `SIGNUPS=open` until their first phone has joined, then close it again.

## Deploy

Production runs on k3s at https://complice.thomascdnns.com, behind Cloudflare, with Flux.

Every push to `main` that touches `server/` runs `.github/workflows/server.yml` on a GitHub Actions runner
on the VPS itself: it runs the tests, builds the image, loads it into k3s, pushes it to ghcr, and pins the
new `sha-…` tag in `k8s-cluster/apps/complice.yaml`. Flux rolls it out a minute or two later. A deploy can
also be started by hand from the repo's Actions tab (Server › Run workflow).

### One-time setup

1. Runner: on github.com/tchardonnens/complice › Settings › Actions › Runners › New self-hosted runner,
   copy the token (the value after `--token`). Then, from this repo on the Mac:

   ```sh
   scp server/tools/setup-vps-runner.sh vps:
   ssh -t vps sudo bash setup-vps-runner.sh <token>
   ```

   It installs Docker if needed, creates a `github-runner` user that may run only
   `k3s ctr images import` as root, and starts the runner as a service with the label `vps`.
2. Access to `k8s-cluster`: make a key with `ssh-keygen -t ed25519 -N "" -f complice-deploy`, add
   `complice-deploy.pub` to k8s-cluster › Settings › Deploy keys with write access, and add the private
   key `complice-deploy` to complice › Settings › Secrets and variables › Actions as `K8S_CLUSTER_DEPLOY_KEY`.
3. The image line in `k8s-cluster/apps/complice.yaml` must read
   `ghcr.io/tchardonnens/complice-server:sha-<hash>`, with `imagePullPolicy: IfNotPresent`.

### By hand

```sh
T=sha-$(git log -1 --format=%h -- .)
docker buildx build --platform linux/amd64 --load -t ghcr.io/tchardonnens/complice-server:$T .
docker save ghcr.io/tchardonnens/complice-server:$T | ssh vps sudo k3s ctr images import -
```

Then pin that tag in `k8s-cluster/apps/complice.yaml`.

In the cluster the APNs key comes from OpenBao (`secret/apps/complice-apns`) through an ExternalSecret.
