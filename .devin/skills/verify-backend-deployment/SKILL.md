---
name: verify-backend-deployment
description: "Run the TLA+/TLC backend deployment verification when changing scripts/install-macos.sh backend locking, staging, release publication, cleanup, crash recovery, or the backends import shim. Use for macOS installer backend deployment changes."
---

# Verify backend deployment

Covered code: `scripts/install-macos.sh` functions `acquire_backend_lock`, `release_backend_lock`, `cleanup_backend_installer`, `cleanup_backend_residue`, `write_backend_shim`, and `install_backend_release`, plus the backend deployment call after `server.py` download.

Last confirmed in sync with commit `22cba4a` (`fix(installer): keep releases when cleanup cannot confirm active link`). If a later change alters the shape, ordering, atomic boundaries, lock ownership, or cleanup behavior of that code, update `formal/backend-deployment/BackendDeploy.tla` from the code before trusting a pass. Move this sync commit forward only after confirming the model again describes the covered code.

## Run

```sh
formal/backend-deployment/check.sh
```

A passing run means all of these happened:

- `BackendDeploy.tla` passed TLC with no invariant violation.
- `BackendDeployBrokenDirect.tla` failed `VisibleSetConsistent`.
- `BackendDeployBrokenEarlyPublish.tla` failed `ActiveComplete`.
- `BackendDeployBrokenCleanup.tla` failed `ActiveReleaseExists`.

If the correct model fails, read the counterexample as installer steps and replay it against the shell code or the isolated installer harness. If a step cannot happen in the code, fix the model. If every step can happen, treat it as a product bug; do not weaken the invariant to make it pass.

If a broken variant passes, the model or check has lost its ability to fail. Fix the verification before using a correct-model pass as evidence.

## Statechart

Read results with the pstack `/statechart` skill. The checked-in correct-model chart is `formal/backend-deployment/statechart.mmd`; regenerate it into a scratch directory when the model or view changes, then replace the file only with the regenerated correct-model chart.

## Bounds

The model uses two installer attempts and four ordered file slots. It covers backend deployment only, not model downloads, Swift build, launchctl, native messaging, or `server.py` deployment. Lock release is modeled after backend publication because later installer steps do not mutate backend deployment state. The implementation uses Python `fcntl.flock` on inherited fd 9 rather than the newer fd-only `lockf` CLI form; do not replace it with `lockf ... 9` without checking oldest supported macOS semantics.
