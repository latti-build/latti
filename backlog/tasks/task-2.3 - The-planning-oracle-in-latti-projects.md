---
id: TASK-2.3
title: The planning oracle in latti-projects
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies:
  - TASK-2.2
parent_task_id: TASK-2
priority: high
type: chore
ordinal: 13000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With traces (TASK-2.2), a plan is brought up to date rather than made, and nothing checks that it is the plan a run with no traces would make.

The oracle: after an edit to each kind of input that planning reads through the engine, the plan the engine brought up to date and a plan made with no traces write the same JSON and Ninja exports. It starts with the project file and a workspace `.cabal` file, and every subtask that makes a stage a task adds its inputs: the lock, the compiler, a source added where a module is looked for.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti-projects` edits the project file and a workspace `.cabal` file, and compares the JSON and Ninja exports of the plan brought up to date with those of a plan made with no traces
- [ ] #2 A difference fails the suite and names the input that was edited
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
