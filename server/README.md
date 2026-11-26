# Complice server

Rust (axum) relay for the Complice app: key directory, encrypted message queues, sealed photos,
Play Mood state, push notifications. State is one JSON file plus a folder of photos.

The server holds nothing it can read: messages, moods and photos are encrypted on the phones,
and couples are stored under the SHA-256 of their code, so the data file isn't a login either.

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
| `SIGNUPS` | `open` | `closed` answers only couple codes already on the server. |

Production runs with `SIGNUPS=closed`, so nobody can make up a code to store files on the public server.
To let a new couple join, set `SIGNUPS=open` until both phones have connected, then close it again.

## Deploy

Production runs on k3s at https://complice.thomascdnns.com, behind Cloudflare. Build the image on the Mac,
load it into k3s, then pin the tag in `k8s-cluster/apps/complice.yaml`; Flux rolls it out.

```sh
T=sha-$(git log -1 --format=%h -- .)
docker buildx build --platform linux/amd64 --load -t ghcr.io/tchardonnens/complice-server:$T .
docker save ghcr.io/tchardonnens/complice-server:$T | ssh vps sudo k3s ctr images import -
```

In the cluster the APNs key comes from OpenBao (`secret/apps/complice-apns`) through an ExternalSecret.
