---
id: TASK-6.1
title: Each file stamped once a run
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies: []
parent_task_id: TASK-6
type: enhancement
ordinal: 32000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`fileDigest` reads a file's modification time and its size apart, and remembers neither: 18,406 stats over 9,848 paths for a no-op `latti build latti:exe:latti`, where Ninja makes 4,305.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Each file is stamped once a run, with one call
- [ ] #2 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
