---
id: TASK-87
title: Files written whole as builders
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:13:38Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 155000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What is written whole to a file or a pipe is a `ByteString` builder (`DESIGN.md` §14, *Paths, text and order*): an export is bytes because the paths in it are. Written as `String`s today: the Ninja export, which makes `build.ninja`, `vars.ninja` and `ghc.ninja` as lists of `String`s and encodes them (`Latti.Export.Ninja`); the generated modules and `cabal_macros.h` (`Latti.Analysis.Autogen`); and response files (`Latti.ResponseFile`, and the build's and the export's own).

The JSON exports are written from a builder already (`encodeToBuilder`, in `Latti.Plan` and `Distribution.Client.ProjectPlanOutput`). The `String` encoder of `Distribution.Client.Utils.Json` has one user left, the logger's JSON line (`Latti.Logger.jsonLogger`).

The Ninja export is the largest of these, and can be a change of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `build.ninja` and the files beside it are written from a `ByteString` builder: `Latti.Export.Ninja` makes no `String` to encode
- [ ] #2 The generated modules, `cabal_macros.h` and response files are written from `ByteString` builders
- [ ] #3 `encodeToString` is gone from `Distribution.Client.Utils.Json`: the logger's JSON line is written from a builder
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
