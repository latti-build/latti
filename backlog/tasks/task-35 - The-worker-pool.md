---
id: TASK-35
title: The worker pool
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:33Z'
labels:
  - worker
milestone: m-4
dependencies: []
type: enhancement
ordinal: 110000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The persistent worker is MercuryTechnologies/ghc-persistent-worker, not checked out: a frontend plugin serving compile requests over stdin/stdout, plus a Unix-socket orchestrator and client that Lattice will not use. Lattice needs a client for the plugin's protocol and a pool: pool sizing, one worker pool per toolchain, one-shot fallback (`DESIGN.md` §10).

The provenance and locking of the worker plugin settle with it (`DESIGN.md` §10): its dependencies have not been checked, and if they are boot packages only, the dependency plugin's rule applies as it stands. One-way: it fixes the export rule (§13) and the digest of every compile through a worker.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A client speaks the worker plugin's stdin/stdout protocol
- [ ] #2 One worker pool per toolchain, sized, with a one-shot fallback
- [ ] #3 On a Template Haskell heavy package the worker beats one-shot, and the gain is measured
- [ ] #4 `DESIGN.md` §10 says where the worker plugin comes from and how it is locked
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
