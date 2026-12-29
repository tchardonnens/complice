------------------------------- MODULE Reset -------------------------------
(* Leave Couple while the notification extension (its own process) is decrypting. Both use the same
   state file under a file lock. App: SecureChannel.reset, deviceKey, pairIfNeeded; StateFile.change. *)
EXTENDS Naturals
CONSTANT Fixes
VARIABLES file,   \* generation of keys in the file; 0: no file
          lock, ext, held, cache, \* the extension: step, the state it holds, the signing key it remembers
          app,
          wrong \* the extension signed with keys the phone no longer has
vars == <<file, lock, ext, held, cache, app, wrong>>
Init == file = 1 /\ lock = "free" /\ ext = "idle" /\ held = 0 /\ cache = 0 /\ app = "in" /\ wrong = FALSE
ExtLock == ext = "idle" /\ lock = "free" /\ lock' = "ext" /\ ext' = "working" /\ held' = file /\ UNCHANGED <<file, cache, app, wrong>>
ExtSave == ext = "working" /\ ext' = "idle" /\ lock' = "free" /\ file' = (IF held = 0 THEN file ELSE held) /\ UNCHANGED <<held, cache, app, wrong>>
ExtSigns == file # 0 /\ cache' = (IF cache = 0 \/ "key" \in Fixes THEN file ELSE cache) /\ wrong' = (wrong \/ cache' # file) /\ UNCHANGED <<file, lock, ext, held, app>>
AppReset == app = "in" /\ ("lock" \in Fixes => lock = "free") /\ file' = 0 /\ app' = "out" /\ UNCHANGED <<lock, ext, held, cache, wrong>>
AppJoins == app = "out" /\ lock = "free" /\ file' = (IF file = 0 THEN 2 ELSE file) /\ app' = "again" /\ UNCHANGED <<lock, ext, held, cache, wrong>>
Next == ExtLock \/ ExtSave \/ ExtSigns \/ AppReset \/ AppJoins
Spec == Init /\ [][Next]_vars
\* After leaving, the old couple's keys are gone for good: joining again starts with new ones.
Forgotten == app = "again" => file = 2
\* The extension signs with the keys the phone has now.
SignsAsMe == ~wrong
=============================================================================
