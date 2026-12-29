------------------------------ MODULE Messages ------------------------------
(* One phone sends chat messages to its partner's through the server's inbox.
   App: SecureChannel.sendMessage, enqueue, flushOutbox, unsend, resend, receive, process,
   sendReceipts; Conversation.apply, addMessage. Server: send_envelope, sync, unsend_envelope,
   ack_inbox. Each action is one atomic step: a request on the server (it holds the store's lock)
   or one locked change of a phone's file.

   Fixes: which of the fixes are in. With all of them every property holds; without one, TLC
   shows how things went wrong. See README.md. *)
EXTENDS Naturals, Sequences, FiniteSets
CONSTANTS Msgs, Fixes
VARIABLES
  outbox,     \* sender: ids waiting for a connection, in order
  sending,    \* sender: message -> "no" | "direct" | "flush" | "resend" while a request is on its way
  flush,      \* sender: what the running flush still has to send; <<"idle">> when none runs
  mine,       \* sender: ids in the conversation file
  delivered,  \* sender: ids marked delivered
  early,      \* sender: receipts for messages not stored yet
  doubt,      \* sender: ids of which an earlier copy may have arrived: a send that timed out, or was sent again
  unsent,     \* sender: ids taken back, and told so
  used,       \* sender: ids written so far
  resent,     \* sender: ids sent again (once each here)
  queue,      \* server: envelopes [id, m, good, fetched]; good: the partner can decrypt it
  net,        \* the partner's fetched copy of the inbox, not processed yet
  toAck,      \* partner: envelope ids processed, not acknowledged yet
  processed,  \* partner: envelope ids never to process again
  received,   \* partner: messages it got (and showed)
  receipts    \* receipts on their way back
vars == <<outbox, sending, flush, mine, delivered, early, doubt, unsent, used, resent, queue, net, toAck, processed, received, receipts>>

Idle == <<"idle">>
Range(s) == {s[i] : i \in 1..Len(s)}
Keep(s, Test(_)) == SelectSeq(s, Test)

Init ==
  /\ outbox = <<>> /\ sending = [m \in Msgs |-> "no"] /\ flush = Idle
  /\ mine = {} /\ delivered = {} /\ early = {} /\ doubt = {} /\ unsent = {} /\ used = {} /\ resent = {}
  /\ queue = <<>> /\ net = <<>> /\ toAck = {} /\ processed = {} /\ received = {} /\ receipts = {}

\* A resend under the message's own id looks already processed to the partner ("resend" fix: its own id).
EnvelopeId(m, how) == IF how = "resend" /\ "resend" \in Fixes THEN <<m, 1>> ELSE <<m, 0>>
Store(m) ==
  /\ mine' = mine \cup {m}
  /\ delivered' = IF "early" \in Fixes /\ m \in early THEN delivered \cup {m} ELSE delivered

Write(m) == \* typed while online
  /\ m \notin used /\ used' = used \cup {m} /\ outbox = <<>>
  /\ sending' = [sending EXCEPT ![m] = "direct"]
  /\ UNCHANGED <<doubt, outbox, flush, mine, delivered, early, unsent, resent, queue, net, toAck, processed, received, receipts>>
WriteOffline(m) == \* deliver: no connection, or behind others already waiting
  /\ m \notin used /\ used' = used \cup {m} /\ outbox' = Append(outbox, m)
  /\ UNCHANGED <<doubt, sending, flush, mine, delivered, early, unsent, resent, queue, net, toAck, processed, received, receipts>>

\* The server takes the request; `good` is whether the partner's phone will be able to decrypt it.
Arrive(m, good) ==
  /\ sending[m] \in {"direct", "flush", "resend"}
  /\ good \/ m \notin resent \* losing it once is enough
  /\ queue' = Append(queue, [id |-> EnvelopeId(m, sending[m]), m |-> m, good |-> good, fetched |-> FALSE])
  /\ sending' = [sending EXCEPT ![m] = @ \o "-ok"]
  /\ UNCHANGED <<doubt, outbox, flush, mine, delivered, early, unsent, used, resent, net, toAck, processed, received, receipts>>
Lost(m) == \* the answer to a direct send never came (timed out): it waits in the outbox
  /\ sending[m] \in {"direct", "direct-ok"}
  /\ sending' = [sending EXCEPT ![m] = "no"] /\ outbox' = Append(outbox, m) /\ doubt' = doubt \cup {m}
  /\ UNCHANGED <<flush, mine, delivered, early, unsent, used, resent, queue, net, toAck, processed, received, receipts>>

Withdraw(q, m) == Keep(q, LAMBDA e : e.m # m)
Sent(m) == \* the answer came: my copy is stored
  /\ sending[m] \in {"direct-ok", "flush-ok", "resend-ok"}
  /\ sending' = [sending EXCEPT ![m] = "no"]
  /\ IF sending[m] = "flush-ok" /\ "flush" \in Fixes /\ m \notin Range(outbox)
     THEN \* taken back while it was on its way: it isn't stored, and is taken back from the server too
          /\ IF \E e \in Range(queue) : e.m = m /\ ~(e.fetched /\ "fetched" \in Fixes)
             THEN queue' = Withdraw(queue, m) /\ UNCHANGED <<mine, unsent, delivered>>
             ELSE /\ Store(m) /\ unsent' = unsent \ {m} /\ UNCHANGED queue \* too late: it shows again, with why
          /\ UNCHANGED outbox
     ELSE /\ outbox' = Keep(outbox, LAMBDA x : x # m)
          /\ IF sending[m] = "resend-ok" THEN UNCHANGED <<mine, delivered>> ELSE Store(m)
          /\ UNCHANGED <<doubt, queue, unsent>>
  /\ UNCHANGED <<doubt, flush, early, used, resent, net, toAck, processed, received, receipts>>

StartFlush ==
  /\ flush = Idle /\ outbox # <<>> /\ flush' = outbox
  /\ UNCHANGED <<doubt, outbox, sending, mine, delivered, early, unsent, used, resent, queue, net, toAck, processed, received, receipts>>
FlushNext ==
  /\ flush # Idle /\ \A m \in Msgs : sending[m] \notin {"flush", "flush-ok"}
  /\ LET next == IF "flush" \in Fixes THEN outbox ELSE flush IN
     IF next = <<>> THEN flush' = Idle /\ UNCHANGED sending
     ELSE /\ sending[Head(next)] = "no"
          /\ flush' = (IF "flush" \in Fixes THEN outbox ELSE Tail(flush))
          /\ sending' = [sending EXCEPT ![Head(next)] = "flush"]
  /\ UNCHANGED <<doubt, outbox, mine, delivered, early, unsent, used, resent, queue, net, toAck, processed, received, receipts>>

Unsend(m) ==
  /\ m \notin unsent
  /\ \/ /\ m \in Range(outbox)
        /\ outbox' = Keep(outbox, LAMBDA x : x # m) /\ UNCHANGED mine
        /\ IF "doubt" \in Fixes /\ m \in doubt
           THEN \* ask the server: only a copy it still has is surely gone; else the app says it may have arrived
                IF (\E e \in Range(queue) : e.m = m) /\ (\A e \in Range(queue) : e.m = m => ~e.fetched)
                THEN queue' = Withdraw(queue, m) /\ unsent' = unsent \cup {m}
                ELSE UNCHANGED <<queue, unsent>>
           ELSE unsent' = unsent \cup {m} /\ UNCHANGED queue
     \/ /\ m \in mine \ delivered /\ m \notin Range(outbox) /\ sending[m] = "no"
        /\ \E e \in Range(queue) : e.m = m
        /\ "fetched" \in Fixes => \A e \in Range(queue) : e.m = m => ~e.fetched
        /\ queue' = Withdraw(queue, m) /\ mine' = mine \ {m} /\ UNCHANGED outbox
        /\ unsent' = (IF "doubt" \in Fixes /\ m \in doubt THEN unsent ELSE unsent \cup {m}) \* gone here, but maybe not there
  /\ UNCHANGED <<doubt, sending, flush, delivered, early, used, resent, net, toAck, processed, received, receipts>>
Resend(m) == \* Send Again, offered while it isn't confirmed
  /\ m \in mine \ delivered /\ m \notin resent /\ sending[m] = "no"
  /\ sending' = [sending EXCEPT ![m] = "resend"] /\ resent' = resent \cup {m} /\ doubt' = doubt \cup {m}
  /\ UNCHANGED <<outbox, flush, mine, delivered, early, unsent, used, queue, net, toAck, processed, received, receipts>>

Fetch ==
  /\ net = <<>> /\ toAck = {} /\ queue # <<>> /\ net' = queue
  /\ queue' = [i \in DOMAIN queue |-> [queue[i] EXCEPT !.fetched = TRUE]]
  /\ UNCHANGED <<doubt, outbox, sending, flush, mine, delivered, early, unsent, used, resent, toAck, processed, received, receipts>>
Process ==
  /\ net # <<>>
  /\ LET e == Head(net) IN
     /\ net' = Tail(net) /\ toAck' = toAck \cup {e.id} /\ processed' = processed \cup {e.id}
     /\ IF e.id \in processed \/ ~e.good THEN UNCHANGED <<received, receipts>>
        ELSE received' = received \cup {e.m} /\ receipts' = receipts \cup {e.m}
  /\ UNCHANGED <<doubt, outbox, sending, flush, mine, delivered, early, unsent, used, resent, queue>>
Ack ==
  /\ net = <<>> /\ toAck # {} /\ toAck' = {} /\ queue' = Keep(queue, LAMBDA e : e.id \notin toAck)
  /\ UNCHANGED <<doubt, outbox, sending, flush, mine, delivered, early, unsent, used, resent, net, processed, received, receipts>>
Receipt(m) ==
  /\ m \in receipts /\ receipts' = receipts \ {m}
  /\ IF m \in mine THEN delivered' = delivered \cup {m} /\ UNCHANGED early
     ELSE early' = early \cup {m} /\ UNCHANGED delivered
  /\ UNCHANGED <<doubt, outbox, sending, flush, mine, unsent, used, resent, queue, net, toAck, processed, received>>

System(m) == \E good \in BOOLEAN : Arrive(m, good)
Next == \/ \E m \in Msgs : Write(m) \/ WriteOffline(m) \/ System(m) \/ Lost(m) \/ Sent(m) \/ Unsend(m) \/ Resend(m) \/ Receipt(m)
        \/ StartFlush \/ FlushNext \/ Fetch \/ Process \/ Ack
Spec == Init /\ [][Next]_vars

\* Nothing on its way anywhere. A flush only starts from an event, so an idle one may leave an outbox behind
\* only if a flush was asked for since; the app asks right after each enqueue, which StartFlush stands for.
Quiet == queue = <<>> /\ net = <<>> /\ toAck = {} /\ receipts = {} /\ \A m \in Msgs : sending[m] = "no"

\* "Deleted" means the partner never gets it.
UnsentStaysUnsent == \A m \in unsent : m \notin received \/ sending[m] \in {"flush", "flush-ok"}
\* Sending again works, whatever happened to the first copy.
ResendArrives == Quiet => \A m \in resent \cap mine : m \in received
\* What the partner has shows as delivered on my phone (else my copy never vanishes).
DeliveredShows == Quiet => \A m \in received \cap mine : m \in delivered
\* A finished flush leaves nothing it was asked to take: what is written during one goes with it.
FlushTakesAll == [][ (flush # Idle /\ flush' = Idle) => outbox = <<>> ]_vars
=============================================================================
