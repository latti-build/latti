---
id: TASK-8.7
title: Field values parsed from their bytes
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies: []
parent_task_id: TASK-8
type: enhancement
ordinal: 55000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`Latti.Lock`, `Latti.ProjectFile` and `Latti.Targets` decode a field's value to a `String` to split it, each with a `splitOn` of its own. They should parse the bytes, as `latti-package` does, where the value's type is Lattice's; a `Cabal-syntax` type is still read through its `Parsec` class, from a `String`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Lock`, `Latti.ProjectFile` and `Latti.Targets` parse a value of one of Lattice's types from its bytes, with no `splitOn` of their own
- [ ] #2 A `Cabal-syntax` type is still read through its `Parsec` class
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
