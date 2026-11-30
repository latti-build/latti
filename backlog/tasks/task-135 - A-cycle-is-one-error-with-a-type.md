---
id: TASK-135
title: A cycle is one error with a type
status: To Do
assignee: []
created_date: '2026-11-30T09:05:07Z'
updated_date: '2026-11-30T09:13:41Z'
labels:
  - text-order
  - engine
dependencies: []
type: enhancement
ordinal: 158500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A list that is one error, such as a cycle, is a type of its own and not an accumulation (`DESIGN.md` §14, *Paths, text and order*). `latti-engine` reports a cycle as a bare list of keys, in two places: `StaticCycle [k]` (`Latti.Engine.Rules.GraphError`), for one through static inputs, and `Cycle [k]` (`Latti.Engine.Scheduler`), for one that the edges of a discovery file close. That the first key is at both ends, and that the list is not empty, is in a comment. A reader of either has to know it to render the cycle, and `Latti.Build` renders them apart.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti-engine` has one type for a cycle, which cannot be empty and whose closing is in the type, not a convention; `GraphError` and the scheduler's failure hold it in place of `[k]`
- [ ] #2 A cycle has one renderer, which `Latti.Build` reports both kinds by
- [ ] #3 `latti-engine`'s suite shows the value for a static cycle and for one that a discovery file closes
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
