---
id: TASK-53.3
title: The inventory, the generated files and the preprocessors read the unit
status: To Do
assignee: []
created_date: '2026-11-24T09:19:05Z'
labels:
  - planning
dependencies: []
parent_task_id: TASK-53
type: enhancement
ordinal: 192000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The third step of TASK-53. After the GHC commands, three parts of the in-library analysis still read Cabal's `PackageDescription` and `LocalBuildInfo`: the inventory of a component's sources (`Latti.Analysis.Sources`), the generated modules and header (`Latti.Analysis.Autogen`), and the preprocessors' invocations (`Distribution.Simple.PreProcess`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The inventory, the generated files and the preprocessors' invocations are made from the unit
- [ ] #2 What still reads the rendered description is Cabal's Backpack configure and the `LocalBuildInfo` of `Latti.Provider`, and `latti/README.md` says so
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
