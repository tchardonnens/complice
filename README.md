# Complice

A private app for two people. Share your mood, chat, and send photos that vanish once they've been seen.
Your partner's mood also shows on your home screen widget.

| Folder | What it is |
| --- | --- |
| [`app/`](app) | The iPhone app (SwiftUI): app, widget, share extension, tests. See [app/README.md](app/README.md). |
| [`server/`](server) | The relay server (Rust, axum). See [server/README.md](server/README.md). |
| [`tla/`](tla) | TLA+ models of the parts where phones and server act at the same time. See [tla/README.md](tla/README.md). |

The two sides share nothing but the HTTP API below. Each side builds, tests and ships on its own.

## How they talk

A couple is two phones. Each phone joins once with a code (`/pair`) and registers its own Ed25519 key, which
never leaves it; every other request is signed with that key, so the server knows which of the two is asking.
The setup code stops working once both phones have joined. If a phone is lost or reinstalled, the partner
creates a one-time invite in Settings (`/invite`) that replaces it.

Everything a person writes is end-to-end encrypted on the phones with the Signal Protocol
([libsignal](https://github.com/signalapp/libsignal): PQXDH key agreement and the Double Ratchet).
The server relays and stores ciphertext it can't read.

| Endpoint | Purpose |
| --- | --- |
| `/pair`, `/invite` | Joining a phone to a couple; one-time invites for a replacement phone. |
| `/keys` | Key directory: each phone's identity key, signed prekey, Kyber prekey and one-time prekeys. |
| `/inbox` | A queue of Signal messages per person: moods, chat messages and photo keys. Kept until acknowledged, since the ratchet can't skip a lost message. |
| `/photos` | Photos, each sealed on the phone with its own AES-256-GCM key; the key travels through `/inbox` first. |
| `/play` | Play Mood state, which both people must agree to. |
| `/events` | A WebSocket that says "changed" whenever the couple's data changes; it carries no content. |
| `/devices` | Push tokens. Notifications never include content. |

Messages and opened photos vanish 30 seconds after they've been seen. During Play Mood they stay until it ends.
Chat messages exist only on the two phones; the server deletes them from `/inbox` once they're delivered.

The server still sees metadata: who sent something to whom and when, Play Mood state, and save requests.

## License

GNU AGPL v3 (see [`LICENSE`](LICENSE)), because the app links Signal's libsignal.
