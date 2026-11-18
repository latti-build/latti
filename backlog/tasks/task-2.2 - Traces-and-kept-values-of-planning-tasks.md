---
id: TASK-2.2
title: Traces and kept values of planning tasks
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies: []
parent_task_id: TASK-2
priority: high
type: enhancement
ordinal: 12000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The task layer runs planning's tasks with no trace and no kept value, so every run plans from nothing.

A verifying trace per task: round by round, the keys it fetched with the digests of their values, and the digest of its own value; a trace that stands gives the value's digest without computing it. A value is serialised by its key's codec, hashed in that form and kept by key and digests, in the engine's database until its format is settled (`DESIGN.md` §16, item 10; TASK-16); a key without a codec computes every run. A file input digests from the engine's stamp cache, without being read. `latti`'s own version is an input of every task.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In `latti-engine`'s suite, over a toy set of keys, a second run computes nothing
- [ ] #2 An edit computes again what it reaches and nothing else
- [ ] #3 A task that computes the same value stops its dependents
- [ ] #4 A file that appears where one was looked for is seen
- [ ] #5 A value is serialised by its key's codec, hashed in that form and kept by key and digests; a key without a codec computes every run
- [ ] #6 A file input digests from the engine's stamp cache, without being read
- [ ] #7 `latti`'s own version is an input of every task
- [ ] #8 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #9 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
