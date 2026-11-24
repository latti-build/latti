---
id: TASK-87
title: Files written whole as builders
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:58Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 155000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A file written whole is a `ByteString` builder (`DESIGN.md` §14). Written as `String`s today: the Ninja export, which makes `build.ninja` as a list of `String`s (`Latti.Export.Ninja`); the generated modules and `cabal_macros.h` (`Latti.Analysis.Autogen`); response files; and JSON, through cabal-install's `String` encoder (`Distribution.Client.Utils.Json`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `build.ninja`, the generated modules, `cabal_macros.h` and response files are written from `ByteString` builders
- [ ] #2 JSON is written from a builder, and `Distribution.Client.Utils.Json`'s `String` encoder is gone
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
