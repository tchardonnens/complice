------------------------------- MODULE Couple -------------------------------
(* Who is in a couple on the server, and which session the partner's phone uses for a linked
   device. Server: authenticate (reads the store, lets go of its lock), then a handler; pair,
   invite, leave (remove_member), link, join_link, unlink, publish_keys, events. App:
   SecureChannel.deliver, whose sessions are kept by name and device number. *)
EXTENDS Naturals, FiniteSets
CONSTANTS Names, Phones, Macs, Fixes
VARIABLES
  members,   \* name -> phone key, or 0
  keys,      \* names with published Signal keys
  linked,    \* set of [name, number, mac]
  last,      \* name -> highest device number ever given
  codes,     \* set of [kind: "invite"|"link", by]
  pending,   \* authenticated requests whose handler hasn't run: [name, phone]
  usedPhones, usedMacs,
  session,   \* the partner's session per device: set of [name, number, mac]
  sockets,   \* open live connections: phones or Macs
  leaked     \* a removed device heard about its old couple
vars == <<members, keys, linked, last, codes, pending, usedPhones, usedMacs, session, sockets, leaked>>
Init == /\ members = [n \in Names |-> 0] /\ keys = {} /\ linked = {} /\ last = [n \in Names |-> 1] /\ codes = {}
        /\ pending = {} /\ usedPhones = {} /\ usedMacs = {} /\ session = {} /\ sockets = {} /\ leaked = FALSE
In == {n \in Names : members[n] # 0}
Current == {members[n] : n \in In} \cup {d.mac : d \in linked}
Hears == leaked' = (leaked \/ ("sockets" \notin Fixes /\ \E s \in sockets : s \notin Current'))
Out(gone) == /\ keys' = keys \ gone /\ linked' = {d \in linked : d.name \notin gone}

Pair(n, p) == \* the setup code, while there's room
  /\ p \notin usedPhones /\ members[n] = 0 /\ Cardinality(In \cup keys) < 2
  /\ usedPhones' = usedPhones \cup {p} /\ members' = [members EXCEPT ![n] = p] /\ sockets' = sockets \cup {p}
  /\ codes' = (IF Cardinality(In) = 1 THEN {} ELSE codes) /\ Hears
  /\ UNCHANGED <<keys, linked, last, pending, usedMacs, session>>
Invite(n) == /\ n \in In /\ codes' = codes \cup {[kind |-> "invite", by |-> n]}
             /\ UNCHANGED <<members, keys, linked, last, pending, usedPhones, usedMacs, session, sockets, leaked>>
Replace(n, p, c) == \* a new phone joins with the partner's invite: the old one is out
  /\ c \in codes /\ c.kind = "invite" /\ c.by # n /\ p \notin usedPhones
  /\ usedPhones' = usedPhones \cup {p} /\ sockets' = sockets \cup {p}
  /\ LET gone == (In \cup keys) \ {c.by} IN
     /\ Out(gone) /\ members' = [m \in Names |-> IF m = n THEN p ELSE IF m \in gone THEN 0 ELSE members[m]]
  /\ codes' = {} /\ Hears
  /\ session' = {s \in session : s.name = c.by} \* the inviter accepts the new identity
  /\ UNCHANGED <<last, pending, usedMacs>>
Leave(n) ==
  /\ n \in In /\ members' = [members EXCEPT ![n] = 0] /\ Out({n})
  /\ codes' = {c \in codes : c.by # n \/ (c.kind = "link" /\ "codes" \notin Fixes)} /\ Hears
  /\ UNCHANGED <<last, pending, usedPhones, usedMacs, session, sockets>>
Link(n) == /\ n \in In /\ codes' = codes \cup {[kind |-> "link", by |-> n]}
           /\ UNCHANGED <<members, keys, linked, last, pending, usedPhones, usedMacs, session, sockets, leaked>>
Join(m, c) ==
  /\ c \in codes /\ c.kind = "link" /\ m \notin usedMacs /\ usedMacs' = usedMacs \cup {m} /\ codes' = codes \ {c}
  /\ LET now == {d.number : d \in {x \in linked : x.name = c.by}}
         top == IF now = {} THEN 1 ELSE CHOOSE x \in now : \A y \in now : y <= x
         number == IF "numbers" \in Fixes THEN last[c.by] + 1 ELSE top + 1
     IN /\ linked' = linked \cup {[name |-> c.by, number |-> number, mac |-> m]}
        /\ last' = [last EXCEPT ![c.by] = IF number > @ THEN number ELSE @]
  /\ sockets' = sockets \cup {m} /\ UNCHANGED <<members, keys, pending, usedPhones, session, leaked>>
Unlink(d) == /\ d \in linked /\ linked' = linked \ {d} /\ Hears
             /\ UNCHANGED <<members, keys, last, codes, pending, usedPhones, usedMacs, session, sockets>>
WriteTo(d) == \* the partner sends to a linked device: a session is started only if there's none
  /\ d \in linked /\ ~\E s \in session : s.name = d.name /\ s.number = d.number
  /\ session' = session \cup {d}
  /\ UNCHANGED <<members, keys, linked, last, codes, pending, usedPhones, usedMacs, sockets, leaked>>
Authenticate(n) == /\ n \in In /\ n \notin keys /\ pending' = pending \cup {[name |-> n, phone |-> members[n]]}
                   /\ UNCHANGED <<members, keys, linked, last, codes, usedPhones, usedMacs, session, sockets, leaked>>
PublishKeys(r) == /\ r \in pending /\ pending' = pending \ {r}
                  /\ keys' = (IF "recheck" \in Fixes /\ members[r.name] # r.phone THEN keys ELSE keys \cup {r.name})
                  /\ UNCHANGED <<members, linked, last, codes, usedPhones, usedMacs, session, sockets, leaked>>
Next == \/ \E n \in Names : Invite(n) \/ Leave(n) \/ Link(n) \/ Authenticate(n) \/ \E p \in Phones : Pair(n, p) \/ \E c \in codes : Replace(n, p, c)
        \/ \E c \in codes, m \in Macs : Join(m, c)
        \/ \E d \in linked : Unlink(d) \/ WriteTo(d)
        \/ \E r \in pending : PublishKeys(r)
Spec == Init /\ [][Next]_vars
TwoPeople == Cardinality(In \cup keys) <= 2
NoGhosts == keys \subseteq In /\ \A d \in linked : d.name \in In
\* What the partner encrypts for a device, that device can read.
RightSession == \A s \in session, d \in linked : (s.name = d.name /\ s.number = d.number) => s.mac = d.mac
RemovedHearsNothing == ~leaked
=============================================================================
