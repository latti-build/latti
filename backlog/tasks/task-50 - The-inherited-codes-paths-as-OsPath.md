---
id: TASK-50
title: The inherited code's paths as OsPath
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:37Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
ordinal: 118000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A path is an `OsPath`, never a `FilePath`, in the inherited `Distribution.*` modules too (`DESIGN.md` §14; `latti/README.md`). The `Distribution.*` modules in `latti/` name `FilePath` in 52 of their 134 modules and `SymbolicPath` in 26. They move to `OsPath` as `Latti.*` does (TASK-48), from the modules `Latti.*` calls inwards, rather than staying on `FilePath` behind a conversion. What stays is what `Cabal-syntax`'s types hold, `SymbolicPath` and the description's fields, converted where each is read.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 No `Distribution.*` module in `latti/` names `FilePath`
- [ ] #2 `SymbolicPath` appears only where `Cabal-syntax`'s types hold it, and is converted where each is read
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
