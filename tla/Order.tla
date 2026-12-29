------------------------------- MODULE Order -------------------------------
(* What only its newest word counts for: a reaction, a mood, a live location's stop. The user
   changes it a few times in a row; each change is its own request. Requests that overlap may reach
   the server in any order, and any may fail. App: AppModel.react and sendMood, SecureChannel.react
   and moveLocation. Server: send_envelope with `replaces` (a waiting envelope with the key goes). *)
EXTENDS Naturals, Sequences
CONSTANTS N, Fixes
VARIABLES made, state, before, shown, settled, theirs,  \* a value: 1..N in the order made; 0 is none
          stopMade, moving, waiting, stopped            \* the location: its stop is change N
vars == <<made, state, before, shown, settled, theirs, stopMade, moving, waiting, stopped>>
Init == made = 0 /\ state = [i \in 1..N |-> "none"] /\ before = [i \in 1..N |-> 0] /\ shown = 0 /\ settled = 0 /\ theirs = 0
        /\ stopMade = FALSE /\ moving = [i \in 1..N |-> "none"] /\ waiting = {} /\ stopped = FALSE
loc == <<stopMade, moving, waiting, stopped>>
val == <<made, state, before, shown, settled, theirs>>

Change == /\ made < N /\ made' = made + 1
          /\ state' = [state EXCEPT ![made + 1] = "sending"] /\ before' = [before EXCEPT ![made + 1] = shown]
          /\ shown' = made + 1 /\ UNCHANGED <<settled, theirs, loc>>
Turn(i) == "queue" \in Fixes => \A j \in 1..(i - 1) : state[j] # "sending"
Deliver(i) == /\ state[i] = "sending" /\ Turn(i) /\ state' = [state EXCEPT ![i] = "sent"] /\ theirs' = i /\ settled' = i
              /\ UNCHANGED <<made, before, shown, loc>>
Fail(i) == /\ state[i] = "sending" /\ Turn(i) /\ state' = [state EXCEPT ![i] = "failed"]
           /\ shown' = (IF "rollback" \in Fixes THEN IF shown = i THEN settled ELSE shown ELSE before[i])
           /\ UNCHANGED <<made, before, settled, theirs, loc>>

\* Moves 1..N-1, then the stop, N. `waiting`: envelopes in the partner's inbox.
Move(i) == /\ ~stopMade /\ i < N /\ moving[i] = "none" /\ moving' = [moving EXCEPT ![i] = "sending"] /\ UNCHANGED <<stopMade, waiting, stopped, val>>
Stop == /\ ~stopMade /\ stopMade' = TRUE /\ moving' = [moving EXCEPT ![N] = "sending"] /\ UNCHANGED <<waiting, stopped, val>>
Arrives(i) == /\ moving[i] = "sending" /\ moving' = [moving EXCEPT ![i] = "sent"]
              /\ waiting' = {j \in waiting : "stop" \in Fixes /\ j = N} \cup {i} /\ UNCHANGED <<stopMade, stopped, val>>
Read == /\ waiting # {} /\ waiting' = {} /\ stopped' = (stopped \/ N \in waiting) /\ UNCHANGED <<stopMade, moving, val>>

Next == Change \/ Stop \/ Read \/ \E i \in 1..N : Deliver(i) \/ Fail(i) \/ Move(i) \/ Arrives(i)
Spec == Init /\ [][Next]_vars
\* Once nothing is on its way, both phones show the same.
SameOnBoth == (\A i \in 1..N : state[i] # "sending") => shown = theirs
\* A stop that the server took ends the partner's live location.
StopArrives == (moving[N] = "sent" /\ waiting = {}) => stopped
=============================================================================
