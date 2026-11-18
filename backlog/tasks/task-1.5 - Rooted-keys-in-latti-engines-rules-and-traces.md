---
id: TASK-1.5
title: Rooted keys in latti-engine's rules and traces
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies:
  - TASK-9
parent_task_id: TASK-1
type: enhancement
ordinal: 93000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine`'s rules and traces key absolute paths. Rooted keys would make a trace independent of where the project and the build directory are, which the store's relocatability wants (`DESIGN.md` §16, item 5; TASK-9). Whether the engine takes the root type as a parameter is decided there.

It is the one part of rooted paths (TASK-1.4) that waits for something, and the only part that holds up the build graph kept in the engine's form (TASK-2.8), whose form it decides with the store's relocatability.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A rule and a trace key a rooted path
- [ ] #2 `latti-engine`'s suite shows a trace that stands after the project and the build directory have moved
- [ ] #3 `DESIGN.md` §11 says whether the engine takes the root type as a parameter
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
