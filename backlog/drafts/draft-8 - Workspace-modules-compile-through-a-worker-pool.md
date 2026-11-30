---
id: DRAFT-8
title: Workspace modules compile through a worker pool
status: Draft
assignee: []
created_date: '2026-11-30T09:05:18Z'
updated_date: '2026-11-30T09:15:06Z'
labels:
  - worker
dependencies: []
type: enhancement
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Compiling a workspace package one module per action means one GHC process per module, each paying GHC's startup and loading the same interfaces and libraries again; Template Haskell heavy code pays most, since every process loads the code its splices run. `DESIGN.md` §10 has a persistent worker for it: a pool of GHC processes that Lattice owns, one pool per toolchain, each serving single-module compile requests over stdin and stdout, with one-shot GHC on identical arguments as the fallback, which is also what the Ninja export runs (§13). Whoever edits a workspace package and rebuilds is who gains.

It waits for two things. A worker serves single-module requests, and a workspace component compiles with one `ghc --make` until it compiles one module per action (TASK-15). And where the worker plugin comes from, how it is locked and whether its protocol serves requests without its project's orchestrator is undecided (TASK-35).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace module compiles through a worker, and its outputs are byte for byte what one-shot GHC writes for the same arguments
- [ ] #2 One pool per toolchain, sized by the job limit, and one-shot GHC where no worker can be had
- [ ] #3 On a Template Haskell heavy package the worker beats one-shot, and the gain is measured and recorded
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
