# Backend deployment formal verification

This directory models the macOS installer backend deployment protocol in `scripts/install-macos.sh`.

## Property

The live `backends` package must always be one complete generation of `__init__.py`, `asr.py`, `runtime.py`, and `translation.py`. A per-file `mv` can make each individual file replacement atomic, but it does not make the four-file package atomic: after the first file is replaced and before the last file is replaced, readers can see a mixed generation. The implementation therefore downloads the complete set into an invisible staging directory, renames it as a complete release, and switches visibility through a release link plus the import shim.

## Model coverage

`BackendDeploy.tla` covers two bounded installer attempts, lock acquisition, per-file staging, download failure, atomic release rename, release-link publication before and after shim installation, installer crash with kernel lock release, crash residue cleanup, and cleanup of incomplete candidates. It also tracks whether each completed release directory still exists, because deleting a published candidate is a distinct crash-recovery failure from publishing it too early. File names are represented by positions `1..4`; installer identities are also generation identities. The file lock is kernel-held on file descriptor 9 and is modeled as released on process crash or at the end of backend publication. The installer acquires it with Python `fcntl.flock` because older macOS `lockf` binaries do not support the fd-only command-line form. Lock wait timeout is outside the safety model because it cannot create an inconsistent state. Process crashes inside a single operating-system atomic rename are represented as happening either before or after that rename.

Invariants:

- `VisibleSetConsistent`: every visible backend file belongs to the same generation.
- `VisibleComplete`: a non-legacy visible generation has completed staging and release rename.
- `ActiveComplete`: the current-release link never names an incomplete release.
- `ActiveReleaseExists`: the current-release link never names a deleted release.
- `VisibleReleaseExists`: the visible generation has not been deleted.
- `ShimmedVisibleMatchesActive`: after shim migration, imports track the current release.
- `LockMutualExclusion`: only one installer is in the backend deployment critical section.

`BackendDeployBrokenDirect.tla` models direct/per-file publication. TLC must reject it with `VisibleSetConsistent`. `BackendDeployBrokenEarlyPublish.tla` models publishing the release link before a complete release exists. TLC must reject it with `ActiveComplete`. `BackendDeployBrokenCleanup.tla` models crash cleanup that deletes a candidate even after it became active. TLC must reject it with `ActiveReleaseExists`. These are implementation-reachable ordering/cleanup bugs, not artificial syntax failures.

`statechart.mmd` is the correct model's generated statechart. Regenerate charts with the pstack `/statechart` skill; run the machine check with `./check.sh`.
