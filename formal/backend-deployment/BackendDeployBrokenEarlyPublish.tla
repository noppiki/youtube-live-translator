---- MODULE BackendDeployBrokenEarlyPublish ----
EXTENDS Integers

Installers == {1, 2}
Files == 1..4

VARIABLES pc, lock, active, shimmed, staged, complete, visibleFiles

vars == <<pc, lock, active, shimmed, staged, complete, visibleFiles>>

Critical(i) == pc[i] \in {"download", "publish", "shim"}

Init ==
  /\ pc = [i \in Installers |-> "idle"]
  /\ lock = 0
  /\ active = 0
  /\ shimmed = FALSE
  /\ staged = [i \in Installers |-> 0]
  /\ complete = [i \in Installers |-> FALSE]
  /\ visibleFiles = [f \in Files |-> 0]

Start(i) ==
  /\ pc[i] = "idle"
  /\ pc' = [pc EXCEPT ![i] = "wait"]
  /\ UNCHANGED <<lock, active, shimmed, staged, complete, visibleFiles>>

Acquire(i) ==
  /\ pc[i] = "wait"
  /\ lock = 0
  /\ lock' = i
  /\ pc' = [pc EXCEPT ![i] = "download"]
  /\ staged' = [staged EXCEPT ![i] = 0]
  /\ UNCHANGED <<active, shimmed, complete, visibleFiles>>

DownloadFile(i) ==
  /\ pc[i] = "download"
  /\ lock = i
  /\ staged[i] < 4
  /\ staged' = [staged EXCEPT ![i] = staged[i] + 1]
  /\ UNCHANGED <<pc, lock, active, shimmed, complete, visibleFiles>>

FailDownload(i) ==
  /\ pc[i] = "download"
  /\ lock = i
  /\ staged[i] < 4
  /\ pc' = [pc EXCEPT ![i] = "failed"]
  /\ lock' = 0
  /\ staged' = [staged EXCEPT ![i] = 0]
  /\ UNCHANGED <<active, shimmed, complete, visibleFiles>>

RenameRelease(i) ==
  /\ pc[i] = "download"
  /\ lock = i
  /\ staged[i] = 4
  /\ complete' = [complete EXCEPT ![i] = TRUE]
  /\ staged' = [staged EXCEPT ![i] = 0]
  /\ pc' = [pc EXCEPT ![i] = "publish"]
  /\ UNCHANGED <<lock, active, shimmed, visibleFiles>>

PublishEarly(i) ==
  /\ pc[i] = "download"
  /\ lock = i
  /\ active' = i
  /\ pc' = [pc EXCEPT ![i] = "shim"]
  /\ IF shimmed
    THEN visibleFiles' = [f \in Files |-> i]
    ELSE UNCHANGED visibleFiles
  /\ UNCHANGED <<lock, shimmed, staged, complete>>

PublishBeforeShim(i) ==
  /\ pc[i] = "publish"
  /\ lock = i
  /\ complete[i]
  /\ ~shimmed
  /\ active' = i
  /\ pc' = [pc EXCEPT ![i] = "shim"]
  /\ UNCHANGED <<lock, shimmed, staged, complete, visibleFiles>>

PublishToLive(i) ==
  /\ pc[i] = "publish"
  /\ lock = i
  /\ complete[i]
  /\ shimmed
  /\ active' = i
  /\ visibleFiles' = [f \in Files |-> i]
  /\ pc' = [pc EXCEPT ![i] = "shim"]
  /\ UNCHANGED <<lock, shimmed, staged, complete>>

InstallShim(i) ==
  /\ pc[i] = "shim"
  /\ lock = i
  /\ shimmed' = TRUE
  /\ visibleFiles' = [f \in Files |-> i]
  /\ pc' = [pc EXCEPT ![i] = "done"]
  /\ lock' = 0
  /\ UNCHANGED <<active, staged, complete>>

Crash(i) ==
  /\ lock = i
  /\ Critical(i)
  /\ pc' = [pc EXCEPT ![i] = "crashed"]
  /\ UNCHANGED <<lock, active, shimmed, staged, complete, visibleFiles>>

RecoverStaleLock(i) ==
  /\ pc[i] = "wait"
  /\ lock \in Installers
  /\ pc[lock] = "crashed"
  /\ staged' = [staged EXCEPT ![lock] = 0]
  /\ complete' = [complete EXCEPT ![lock] = IF active = lock THEN complete[lock] ELSE FALSE]
  /\ lock' = 0
  /\ UNCHANGED <<pc, active, shimmed, visibleFiles>>

Terminal(i) ==
  /\ pc[i] \in {"done", "failed", "crashed"}
  /\ UNCHANGED vars

Next ==
  \E i \in Installers:
    \/ Start(i)
    \/ Acquire(i)
    \/ DownloadFile(i)
    \/ FailDownload(i)
    \/ RenameRelease(i)
    \/ PublishEarly(i)
    \/ PublishBeforeShim(i)
    \/ PublishToLive(i)
    \/ InstallShim(i)
    \/ Crash(i)
    \/ RecoverStaleLock(i)
    \/ Terminal(i)

Spec == Init /\ [][Next]_vars

VisibleSetConsistent ==
  \A f, g \in Files: visibleFiles[f] = visibleFiles[g]

VisibleComplete ==
  LET gen == visibleFiles[1]
  IN gen = 0 \/ (gen \in Installers /\ complete[gen])

ActiveComplete ==
  active = 0 \/ complete[active]

ShimmedVisibleMatchesActive ==
  shimmed => visibleFiles[1] = active

LockMutualExclusion ==
  \A i, j \in Installers:
    (Critical(i) /\ Critical(j)) => i = j

====
