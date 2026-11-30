---
id: TASK-92
title: No output takes its order from a map's keys unstated
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:40Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 160000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An output's order is sorted by a named comparison, or the code says that it takes a map's keys' order and why (`DESIGN.md` §14, *Paths, text and order*). The order of `OsPath`s is that of the platform's representation, and is not the same on every platform: an export, a lock or a digest that takes its order from the keys of a map of paths differs between Windows and POSIX with no line of code saying so.

Nobody has looked for the places (`latti/README.md`, "Is it the design?"). `Latti.*` has 52 uses of `Map.toList`, `Map.keys`, `Map.elems`, `Set.toList` and their like in 17 modules; which of them reach an output is not known, and finding that out is the first half of the work.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In the modules that write an export, the lock, a digest or a list in a message (`Latti.Export`, `Latti.Export.Ninja`, `Latti.Export.Json`, `Latti.Lock`, `Latti.Locking`, `Latti.Build`, `Latti.Logger`, and `latti-engine`'s `Rebuilder` and `Trace`), every traversal of a `Map` or a `Set` whose order reaches an output sorts by a comparison it names, or has a comment saying that the keys' order is the one wanted and why
- [ ] #2 The notes list each such traversal, by module and function, with which of the two it has
- [ ] #3 Where the keys are paths, the comparison is the same on every platform, or the comment says why the platform's order is the one wanted
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
