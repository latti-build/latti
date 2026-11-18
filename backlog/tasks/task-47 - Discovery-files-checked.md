---
id: TASK-47
title: Discovery files checked
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-18T09:40:00Z'
labels:
  - graph-constructor
  - engine
dependencies: []
type: enhancement
ordinal: 115000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The executor takes a path in a discovery edge's file that is neither a declared artifact nor a source for a source: a path under an output directory that no node writes goes unnoticed (`DESIGN.md` §11; the departure is in §17). It should refuse it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The executor refuses a path in a discovery edge's file that is neither a declared artifact nor a source, and names the path
- [ ] #2 A case in `latti-engine`'s suite over a toy graph shows the error
- [ ] #3 The exports are unaffected
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
