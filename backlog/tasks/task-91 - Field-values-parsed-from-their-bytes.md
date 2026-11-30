---
id: TASK-91
title: Field values parsed from their bytes
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:39Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 159000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`Latti.Lock` and `Latti.ProjectFile` decode a field's value to a `String` to split it, each with a `splitOn` of its own, where `latti-package` parses a value from the bytes the field layer gives it (`Latti.Package.Value`). A value of one of Lattice's types, such as a platform, a source or a package's entry, is parsed from its bytes; a `Cabal-syntax` type is still read through its `Parsec` class, from a `String`, since that is what the library takes (`DESIGN.md` §14, *Paths, text and order*).

`Latti.Targets` splits too (`splitOnColon`), but a target is a command-line argument, not a field's value, and is not this task's.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Lock` and `Latti.ProjectFile` parse a value of one of Lattice's types from its bytes: neither has a `splitOn` of its own, nor decodes a whole value to a `String` to split it
- [ ] #2 A `Cabal-syntax` type is still read through its `Parsec` class
- [ ] #3 The `lock` and `projectfile` suites pass with no case changed, and `latti.lock` of this repository is written back unchanged
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
