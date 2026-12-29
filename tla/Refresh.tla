------------------------------ MODULE Refresh ------------------------------
(* What the app shows of the server's state while refreshes overlap with each other, with what the
   user does (AppModel.optimistic) and with the live connection. The state is Play Mood: "on" at
   first, with messages kept only while it's on. App: AppModel.refresh, optimistic, tickMessages,
   stayLive. Server: sync, stop_play, start_play, events. *)
EXTENDS Naturals, FiniteSets
CONSTANTS Changes, Fixes
VARIABLES
  server,    \* version of the server's state; odd: Play Mood is on
  shown,     \* version the app shows; a stop in progress shows as "off" without a version
  off,       \* the app shows Play Mood off before the server agreed
  known,     \* the app has heard from the server since launch
  refreshes, \* running refreshes: [n: order started, at: version read, or 0]
  started, newest, \* count of refreshes; the newest applied (or made stale by an action)
  stopping,  \* "no" | "sent": my own stop is on its way
  live,      \* "off" | "asked" | "on": the socket; only an "on" one hears of changes
  heard,     \* a "changed" frame waits
  kept,      \* the Play Mood messages are still on this phone
  budget     \* bounds the partner's changes, my stops and the connection's losses
vars == <<server, shown, off, known, refreshes, started, newest, stopping, live, heard, kept, budget>>
On(v) == v % 2 = 1
Init == /\ server = 1 /\ shown = 0 /\ off = TRUE /\ known = FALSE /\ refreshes = {} /\ started = 0 /\ newest = 0
        /\ stopping = "no" /\ live = "off" /\ heard = FALSE /\ kept = TRUE /\ budget = Changes
Start == /\ started' = started + 1 /\ refreshes' = refreshes \cup {[n |-> started + 1, at |-> 0]}

Connect == /\ live = "off" /\ live' = "asked" /\ Start \* socket.resume(), then a refresh at once
           /\ UNCHANGED <<server, shown, off, known, newest, stopping, heard, kept, budget>>
Subscribe == /\ live = "asked" /\ live' = "on" /\ heard' = (heard \/ "hello" \in Fixes)
             /\ UNCHANGED <<server, shown, off, known, refreshes, started, newest, stopping, kept, budget>>
Drop == /\ live = "on" /\ budget > 0 /\ budget' = budget - 1 /\ live' = "off" /\ heard' = FALSE
        /\ UNCHANGED <<server, shown, off, known, refreshes, started, newest, stopping, kept>>
Hear == /\ heard /\ heard' = FALSE /\ Start
        /\ UNCHANGED <<server, shown, off, known, newest, stopping, live, kept, budget>>
PartnerChanges == /\ budget > 0 /\ budget' = budget - 1 /\ server' = server + 1 /\ heard' = (heard \/ live = "on")
                  /\ UNCHANGED <<shown, off, known, refreshes, started, newest, stopping, live, kept>>
Read(r) == /\ r.at = 0 /\ refreshes' = (refreshes \ {r}) \cup {[r EXCEPT !.at = server]}
           /\ UNCHANGED <<server, shown, off, known, started, newest, stopping, live, heard, kept, budget>>
Apply(r) == /\ r.at > 0 /\ refreshes' = refreshes \ {r}
            /\ IF stopping # "no" \/ ("newest" \in Fixes /\ r.n <= newest) THEN UNCHANGED <<shown, off, known, newest>>
               ELSE shown' = r.at /\ off' = ~On(r.at) /\ known' = TRUE /\ newest' = r.n
            /\ UNCHANGED <<server, started, stopping, live, heard, kept, budget>>
StopPlay == /\ stopping = "no" /\ ~off /\ stopping' = "sent" /\ off' = TRUE /\ budget > 0 /\ budget' = budget - 1
            /\ UNCHANGED <<server, shown, known, refreshes, started, newest, live, heard, kept>>
Settle == /\ stopping' = "no" /\ newest' = started /\ Start
StopDone == /\ stopping = "sent" /\ server' = (IF On(server) THEN server + 1 ELSE server) /\ Settle
            /\ UNCHANGED <<shown, off, known, live, heard, kept, budget>>
StopFails == /\ stopping = "sent" /\ off' = FALSE /\ Settle
             /\ UNCHANGED <<server, shown, known, live, heard, kept, budget>>
Tick == \* the 1 s tick deletes seen Play Mood messages once it's off
        /\ off /\ kept /\ ("confirmed" \in Fixes => known /\ stopping = "no") /\ kept' = FALSE
        /\ UNCHANGED <<server, shown, off, known, refreshes, started, newest, stopping, live, heard, budget>>

Next == Connect \/ Subscribe \/ Drop \/ Hear \/ PartnerChanges \/ StopPlay \/ StopDone \/ StopFails \/ Tick
        \/ \E r \in refreshes : Read(r) \/ Apply(r)
Spec == Init /\ [][Next]_vars
Settled == refreshes = {} /\ live = "on" /\ ~heard /\ stopping = "no"
\* Once everything has come in, the screen shows what the server has.
ShowsTheServer == Settled => (off = ~On(server))
\* Messages are only deleted once Play Mood has really ended (the server's version passed "on").
KeptWhileOn == kept \/ server > 1
=============================================================================
