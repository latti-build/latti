---
id: TASK-31
title: The ordered source list with shadowing
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:28Z'
labels:
  - solver
  - sources
milestone: m-6
dependencies: []
type: feature
ordinal: 80000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The solver takes one source, not an ordered list. `DESIGN.md` §5 has an ordered list of sources, an earlier one shadowing a later one.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Resolution takes an ordered list of sources, and a package in an earlier source shadows the same package in a later one
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Comments

<!-- COMMENTS:BEGIN -->
created: 2026-11-30T09:15:28Z

---

Archived: a workspace package at a path already shadows the index (`Latti.Solve`), and the next source that shadows is an entry of `dependencies:`, whose criterion is in TASK-26.

---
<!-- COMMENTS:END -->
