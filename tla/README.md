# TLA+ models

Each file models one part of Complice where phones, processes and the server act at the same time, and
says which functions it stands for. TLC, the TLA+ model checker, tries every order those steps can
happen in, up to the bounds in `check.py`.

```sh
curl -LO https://github.com/tlaplus/tlaplus/releases/latest/download/tla2tools.jar   # needs Java
python3 check.py tla2tools.jar            # all of them, about two minutes
python3 check.py tla2tools.jar Messages   # one
```

| Model | What it covers |
| --- | --- |
| `Messages.tla` | A chat message: sending, the outbox, Send Again, deleting, acknowledging, receipts. |
| `Order.tla` | What only its newest word counts for: moods, reactions, a live location's stop. |
| `Refresh.tla` | Overlapping refreshes, changes shown before the server agrees, the live connection, Play Mood. |
| `Couple.tla` | Joining, invites, leaving, linking and unlinking a Mac, and requests that overlap with them. |
| `Photos.tla` | A view-once photo, from Send to opened. |
| `Reset.tla` | Leave Couple while the notification extension uses the same files. |
| `Nearby.tla` | Both phones tapping Connect. |

`Fixes` names the rules the code follows because a model showed what goes wrong without them.
`check.py` checks that every property holds with all of them, and that it fails without each one, so a
model that no longer sees its bug is noticed. When you change one of these flows in the app or the
server, change its model first.

They check the design, not the code itself: a mistake in writing a step down in Swift or Rust is for
the tests. Not modeled: encryption (libsignal's), drawing, and stickers and GIFs beyond the messages
that carry them. A send that times out is taken to have arrived by then or not at all.
