---
id: TASK-111
title: A --make node takes its share of the job semaphore through -jsem
status: To Do
assignee: []
created_date: '2026-11-24T08:12:39Z'
labels:
  - engine
dependencies: []
type: enhancement
ordinal: 183000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A dependency's component is one `ghc --make` with GHC's own `-j` (`DESIGN.md` §10), and the node takes its share of the engine's job semaphore (§11) through GHC's `-jsem`, as cabal-install does. Without it, `-j` on the build and `-j` inside each `--make` multiply.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A `--make` node is given the engine's job semaphore with `-jsem`, and the processes of a build stay within `-j`
- [ ] #2 The export, which has no semaphore, is unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
