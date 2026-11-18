---
id: TASK-8.2
title: Arguments and the environment as OsStrings
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies:
  - TASK-1.1
parent_task_id: TASK-8
type: enhancement
ordinal: 50000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Arguments and the environment are `OsString`s (`DESIGN.md` §14): `Latti.Cmd`'s text pieces, and the arguments and environment of `Latti.Invocation` and `Latti.Run`. A `String` only in `Latti.Process`, where `process` takes one.

It comes after the preprocessors' invocations are commands (TASK-1.1), which rewrites `Latti.Invocation`'s text.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Cmd`'s text pieces, and the arguments and environment of `Latti.Invocation` and `Latti.Run`, are `OsString`s
- [ ] #2 A `String` argument appears only in `Latti.Process`
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
