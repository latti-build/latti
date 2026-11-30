---
id: DRAFT-6
title: 'No per-project build directory: outputs live in the global store'
status: Draft
assignee: []
created_date: '2026-11-30T09:05:18Z'
updated_date: '2026-11-30T09:18:21Z'
labels:
  - engine
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti` builds every unit under the project's build directory, `.latti/build/<unit>/`, and unpacks dependencies under `.latti/src/` (`latti/README.md`, "No store; one build style under the project's build directory"). `DESIGN.md` §9 has no per-project build directory and no equivalent of `dist-newstyle`: outputs live in the global store, and a built package is a view assembled from cached actions.

Held for two reasons. Where the few per-project files live, and what `latti clean` removes, is undecided (TASK-98). And it is large: every path of the graph, the unit directories that registration records are relative to, the unpacked sources, the helpers and the committed exports move with it. It is split into tasks once TASK-98 is answered. Restoring outputs from the store (TASK-118) and sharing the store between clones (TASK-12) keep the build directory. An environment whose package database points into the store (`DESIGN.md` §9) needs a unit's outputs to be kept there.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A build writes nothing under the project but the per-project files `DESIGN.md` §9 names
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
