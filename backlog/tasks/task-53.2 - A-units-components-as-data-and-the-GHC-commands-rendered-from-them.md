---
id: TASK-53.2
title: A unit's components as data, and the GHC commands rendered from them
status: To Do
assignee: []
created_date: '2026-11-24T09:19:04Z'
labels:
  - planning
dependencies: []
parent_task_id: TASK-53
type: enhancement
ordinal: 191000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The second step of TASK-53. A component's options are data only as Cabal's `GhcOptions`, made for each action from `Latti.Analysis.UnitOptions`, Cabal's `BuildInfo` and the component's `ComponentLocalBuildInfo`; the steps read options back from that record. The unit holds each component's modules, sources and options, from the package model, and the compiles, the extra sources' compiles and the links are rendered from it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A unit's component holds its modules, source directories, language and extensions, the options of each tool and its C and other sources, from the configured package model, with rooted paths
- [ ] #2 `Latti.Analysis.Compile`, `ExtraSources`, `Link` and `Component` render each GHC command from the unit; no `GhcOptions` is made, and no step reads an option back from a command
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
