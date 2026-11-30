---
id: TASK-50
title: The inherited modules that remain hold no `FilePath`
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:44Z'
labels:
  - graph-constructor
dependencies: []
priority: low
type: enhancement
ordinal: 118000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A path is an `OsPath`, never a `FilePath`, in the inherited `Distribution.*` modules too (`DESIGN.md` §14, *Paths, text and order*; `latti/README.md`, "Is it the design?"). They read and write files, and a `FilePath` reaches the file system through the locale's encoding, so leaving them on `FilePath` behind a conversion where they meet `Latti.*` would not make their paths name the right file.

Of the 131 `Distribution.*` modules in `latti/`, 50 name `FilePath`, on 364 lines, in modules of 20,027 lines together, and 20 name `SymbolicPath` (counted with `rg` on 2026-11-30). The count falls by itself as inherited modules are replaced by `Latti.*` ones. So the work is taken by group of modules, from the modules `Latti.*` calls inwards, each group a change of its own, and after the analysis and the graph hold rooted paths (TASK-48, TASK-130): an order, not a dependency. What stays is what `Cabal-syntax`'s types hold, `SymbolicPath` and the description's fields, converted where each is read.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 No `Distribution.*` module in `latti/` names `FilePath`, but where it calls `Cabal-syntax` or `process`: `rg -l '\bFilePath\b' latti/src/Distribution` lists those modules only, and the notes name them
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
