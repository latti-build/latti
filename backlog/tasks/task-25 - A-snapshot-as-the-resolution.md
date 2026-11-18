---
id: TASK-25
title: A snapshot as the resolution
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - solver
  - project
milestone: m-2
dependencies: []
ordinal: 106000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M2 proves package sources, the store for dependencies and the environment without a solver: a snapshot is the resolution, the degenerate case of `DESIGN.md` §5. The project-file field naming a snapshot is open (`DESIGN.md` §16, item 12).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project names a snapshot, and its resolution is the snapshot's versions, with no solve
- [ ] #2 `DESIGN.md` §4 has the field naming a snapshot
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
