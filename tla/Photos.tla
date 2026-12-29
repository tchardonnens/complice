------------------------------- MODULE Photos -------------------------------
(* One view-once photo, from Send to opened. App: SecureChannel.sendPhoto, AppModel.deliverPhoto
   and its Retry, preload, openedData, sendUnsentOpens. Server: send_photo, open_photo,
   unsend_photo, whose record (the data file) and bytes (a file of its own) are saved apart: the
   server may stop in between. *)
EXTENDS Naturals, FiniteSets
CONSTANTS Ids, Fixes
VARIABLES
  try,      \* sender: "idle" | "key" (key goes first) | "upload" | "failed" | "done"
  id,       \* the id this try uses
  keySent,  \* ids whose key reached the partner
  keyLost,  \* ids whose key went over a nearby link that dropped
  nearby,   \* the link between the phones is up
  records, opened, bytes, \* server: the photos listed, those opened, the files
  half,     \* "none" | "unsend": the server is between its two steps
  preloaded, told, \* partner: ids downloaded ahead; opened here and still to tell the server
  views,    \* id -> times shown
  taken, down \* the sender took it back; server hiccups left
vars == <<try, id, keySent, keyLost, nearby, records, opened, bytes, half, preloaded, told, views, taken, down>>
Init == /\ try = "idle" /\ id = 1 /\ keySent = {} /\ keyLost = {} /\ nearby \in BOOLEAN /\ records = {} /\ opened = {} /\ bytes = {}
        /\ half = "none" /\ preloaded = {} /\ told = {} /\ views = [i \in Ids |-> 0] /\ taken = FALSE /\ down = 2
rest == <<records, opened, bytes, half, preloaded, told, views, taken>>
Send == /\ try = "idle" /\ try' = "key" /\ UNCHANGED <<id, keySent, keyLost, nearby, down, rest>>
SendKey == /\ try = "key" /\ try' = "upload"
           /\ \/ keySent' = keySent \cup {id} /\ UNCHANGED <<keyLost, nearby>>
              \/ nearby /\ "key" \notin Fixes /\ nearby' = FALSE /\ keyLost' = keyLost \cup {id} /\ UNCHANGED keySent
           /\ UNCHANGED <<id, down, rest>>
Upload(answered) == \* a second upload of the same id is refused as already there, which counts as sent
  /\ try = "upload" /\ half = "none" /\ (answered \/ down > 0)
  /\ records' = records \cup {id} /\ bytes' = (IF id \in records THEN bytes ELSE bytes \cup {id})
  /\ try' = (IF answered THEN "done" ELSE "failed") /\ down' = (IF answered THEN down ELSE down - 1)
  /\ UNCHANGED <<id, keySent, keyLost, nearby, opened, half, preloaded, told, views, taken>>
Retry == /\ try = "failed" /\ try' = "key"
         /\ IF "retry" \in Fixes THEN UNCHANGED id ELSE id + 1 \in Ids /\ id' = id + 1
         /\ UNCHANGED <<keySent, keyLost, nearby, down, rest>>
Preload(i) == /\ i \in (records \cap bytes \cap keySent) \ (opened \cup told) /\ i \notin preloaded /\ preloaded' = preloaded \cup {i}
              /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, opened, bytes, half, told, views, taken, down>>
View(i) == views' = [views EXCEPT ![i] = IF @ < 3 THEN @ + 1 ELSE @]
OpenPreloaded(i) == /\ i \in preloaded /\ i \in records \ (opened \cup told) /\ preloaded' = preloaded \ {i} /\ told' = told \cup {i} /\ View(i)
                    /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, opened, bytes, half, taken, down>>
OpenOnline(i) == /\ i \in (records \cap bytes \cap keySent) \ (opened \cup told) /\ i \notin preloaded /\ half = "none"
                 /\ opened' = opened \cup {i} /\ bytes' = bytes \ {i} /\ View(i)
                 /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, half, preloaded, told, taken, down>>
Tell(i) == /\ i \in told /\ half = "none" /\ told' = told \ {i} /\ opened' = opened \cup {i} /\ bytes' = bytes \ {i}
           /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, half, preloaded, views, taken, down>>
TellFails(i) == \* 502 or 503 while the server restarts
  /\ i \in told /\ down > 0 /\ down' = down - 1 /\ told' = (IF "tell" \in Fixes THEN told ELSE told \ {i})
  /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, opened, bytes, half, preloaded, views, taken>>
Unsend == /\ try = "done" /\ half = "none" /\ id \in records \ opened /\ half' = "unsend" /\ taken' = TRUE
          /\ IF "save" \in Fixes THEN records' = records \ {id} /\ UNCHANGED bytes ELSE bytes' = bytes \ {id} /\ UNCHANGED records
          /\ UNCHANGED <<try, id, keySent, keyLost, nearby, opened, preloaded, told, views, down>>
UnsendRest == /\ half = "unsend" /\ half' = "none" /\ records' = records \ {id} /\ bytes' = bytes \ {id}
              /\ UNCHANGED <<try, id, keySent, keyLost, nearby, opened, preloaded, told, views, taken, down>>
Crash == /\ half = "unsend" /\ down > 0 /\ down' = down - 1 /\ half' = "none"
         /\ UNCHANGED <<try, id, keySent, keyLost, nearby, records, opened, bytes, preloaded, told, views, taken>>
Next == Send \/ SendKey \/ Retry \/ Unsend \/ UnsendRest \/ Crash \/ (\E a \in BOOLEAN : Upload(a))
        \/ \E i \in Ids : Preload(i) \/ OpenPreloaded(i) \/ OpenOnline(i) \/ Tell(i) \/ TellFails(i)
Spec == Init /\ [][Next]_vars
ViewOnce == \A i \in Ids : views[i] <= 1
SentOnce == Cardinality(records) <= 1
\* A photo in the conversation can be opened: its bytes and its key are there.
Openable == half = "none" => records \ (opened \cup told) \subseteq (bytes \cap (keySent \cup (IF try = "key" THEN {id} ELSE {})))
=============================================================================
