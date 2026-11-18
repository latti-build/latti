---
id: TASK-7.8
title: 'Session step 7: latti repl'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T08:47:00Z'
labels:
  - cli
dependencies:
  - TASK-7.2
  - TASK-7.6
parent_task_id: TASK-7
type: feature
ordinal: 45000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti repl [TARGET...]`: targets as `build` takes them; with none, the package in the current directory, its library first, as `latti run` picks its program. Build the session for those components (TASK-7.6), then run `ghc --interactive` with the unit files, the first target's unit last, since GHCi makes the last `-unit` the active one. The spawn, the Ctrl-C handling and the exit status are `latti run`'s, moved into one function both use.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti repl [TARGET...]` takes targets as `build` takes them; with none, the package in the current directory, its library first
- [ ] #2 It builds the session for those components and runs `ghc --interactive` with the unit files, the first target's unit last
- [ ] #3 An instantiation of an indefinite unit is refused, naming it
- [ ] #4 The spawn, the Ctrl-C handling and the exit status are `latti run`'s, in one function both use
- [ ] #5 With GHC before 9.4, the first target alone, with its flags
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
