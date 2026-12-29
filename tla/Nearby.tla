------------------------------- MODULE Nearby -------------------------------
(* Two phones offline side by side, both showing Connect. App: Core/Nearby.swift. An invitation is
   answered by the state the other phone is in; a refused one ends as .found again. *)
EXTENDS Naturals
CONSTANT Fixes
VARIABLES state, invite \* invite[p]: "none" | "sent" by p
vars == <<state, invite>>
P == {1, 2}
Other(p) == 3 - p
Init == state = [p \in P |-> "found"] /\ invite = [p \in P |-> "none"]
Connect(p) == state[p] = "found" /\ invite[p] = "none" /\ state' = [state EXCEPT ![p] = "connecting"] /\ invite' = [invite EXCEPT ![p] = "sent"]
Accepts(q) == state[q] = "found" \/ ("both" \in Fixes /\ state[q] = "connecting" /\ q < Other(q))
Answer(p) == /\ invite[p] = "sent" /\ invite' = [invite EXCEPT ![p] = "none"]
             /\ LET q == Other(p) IN
                IF Accepts(q) THEN state' = [state EXCEPT ![p] = "connected", ![q] = "connected"]
                ELSE state' = IF state[p] = "connected" THEN state ELSE [state EXCEPT ![p] = IF "both" \in Fixes /\ invite[q] = "sent" THEN "connecting" ELSE "found"]
Next == \E p \in P : Connect(p) \/ Answer(p)
Spec == Init /\ [][Next]_vars /\ WF_vars(\E p \in P : Answer(p))
\* Once both have tapped Connect and the invitations are answered, they are connected.
BothTapped == [][ (invite[1] = "sent" /\ invite[2] = "sent") => (state'[1] # "found" /\ state'[2] # "found") ]_vars
=============================================================================
