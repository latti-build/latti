---
id: TASK-1.7
title: Inputs from the command
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies:
  - TASK-1.1
parent_task_id: TASK-1
type: enhancement
ordinal: 8000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Declaring an action checks that every input piece of its command is among its inputs and every output piece among its outputs. Buck2 collects instead: an action's inputs are what its command names, plus hidden ones. `DESIGN.md` §8 (*commands are values*, *Later*) has Lattice collect an action's inputs from its command rather than check them, once no command holds a path as text, which is what TASK-1.1 leaves.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An action's inputs are collected from its command, plus the hidden ones it declares; none is listed beside the command and checked against it
- [ ] #2 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
