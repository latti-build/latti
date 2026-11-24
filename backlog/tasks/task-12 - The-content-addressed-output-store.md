---
id: TASK-12
title: The content-addressed output store
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:18Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: feature
ordinal: 61000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` has no store: every unit builds under the project's build directory, `.latti/build/`. Lattice has a global action-keyed store and no per-project build directory (`DESIGN.md` §9).

M0 puts a `Store` interface in the engine, with the content-addressed file area behind it: a value is a digest, the bytes are in the store, and materialisation is a separate cheap step (`DESIGN.md` §11). M0 must answer how a file-valued key behaves. Store relocatability settles with it (TASK-9).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A file-valued key's fetch returns a digest; the store holds the bytes; materialisation is a separate step
- [ ] #2 Outputs land in a global store, outside the project
- [ ] #3 From two clones of a project sharing one store, the second build runs no action
- [ ] #4 It uses no Unix-only feature (`DESIGN.md` §14), and its suite passes on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
