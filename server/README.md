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

Every push to `main` that touches `server/` runs `.github/workflows/server-image.yml`: it runs the tests,
builds the amd64 image and pushes `ghcr.io/tchardonnens/complice-server:main-<sha>-<timestamp>` (and
`sha-<sha>`). Flux's image automation on the VPS sees the new tag, writes it into
`k8s-cluster/apps/complice.yaml` and rolls it out. A run can also be started by hand from the Actions tab.

### One-time setup on the VPS

1. Install Flux's image controllers (once per cluster): rerun bootstrap with
   `--components-extra=image-reflector-controller,image-automation-controller` and
   `--read-write-key` so Flux can commit to `k8s-cluster`.
2. Let the cluster pull the private image. Create a GitHub token (classic) with only `read:packages`, then:

   ```sh
   kubectl -n complice create secret docker-registry ghcr \
     --docker-server=ghcr.io --docker-username=tchardonnens --docker-password=<token>
   ```

   and add `imagePullSecrets: [{name: ghcr}]` to the Deployment's pod spec.
3. Mark the image line in `k8s-cluster/apps/complice.yaml` so Flux knows what to update:

   ```yaml
   image: ghcr.io/tchardonnens/complice-server:sha-xxxxxxx # {"$imagepolicy": "flux-system:complice-server"}
   ```

4. Add these to `k8s-cluster` (for example `apps/complice-image.yaml`) and push:

   ```yaml
   apiVersion: image.toolkit.fluxcd.io/v1
   kind: ImageRepository
   metadata: {name: complice-server, namespace: flux-system}
   spec:
     image: ghcr.io/tchardonnens/complice-server
     interval: 1m
     secretRef: {name: ghcr}   # the same secret, created in flux-system too
   ---
   apiVersion: image.toolkit.fluxcd.io/v1
   kind: ImagePolicy
   metadata: {name: complice-server, namespace: flux-system}
   spec:
     imageRepositoryRef: {name: complice-server}
     filterTags:
       pattern: '^main-[a-f0-9]+-(?P<ts>[0-9]+)$'
       extract: '$ts'
     policy:
       numerical: {order: asc}
   ---
   apiVersion: image.toolkit.fluxcd.io/v1
   kind: ImageUpdateAutomation
   metadata: {name: k8s-cluster, namespace: flux-system}
   spec:
     interval: 5m
     sourceRef: {kind: GitRepository, name: flux-system}
     git:
       checkout: {ref: {branch: main}}
       commit:
         author: {name: fluxbot, email: fluxbot@users.noreply.github.com}
         messageTemplate: 'complice-server: {{range .Changed.Changes}}{{.NewValue}} {{end}}'
       push: {branch: main}
     update: {path: ./apps, strategy: Setters}
   ```

   Older Flux versions use `v1beta2` for these three kinds; `flux version` says which you have.

`flux get images all` shows the newest tag Flux found and what it last wrote.

### By hand, without GitHub

```sh
T=sha-$(git log -1 --format=%h -- .)
docker buildx build --platform linux/amd64 --load -t ghcr.io/tchardonnens/complice-server:$T .
docker save ghcr.io/tchardonnens/complice-server:$T | ssh vps sudo k3s ctr images import -
```

Then pin that tag in `k8s-cluster/apps/complice.yaml`. Image automation would replace it with the newest
`main-` tag on its next run, so suspend it first: `flux suspend image update k8s-cluster`.

In the cluster the APNs key comes from OpenBao (`secret/apps/complice-apns`) through an ExternalSecret.
