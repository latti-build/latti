---
id: TASK-48
title: The analysis names rooted paths
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T04:01:32Z'
labels:
  - graph-constructor
milestone: m-9
dependencies: []
type: enhancement
ordinal: 116000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
In `Latti.*` a path is a `Latti.Path.Rooted` (`CLAUDE.md`, "Paths carry their root"; `DESIGN.md` §8, *paths are rooted*). The graph constructor has them (`Latti.Analysis.Graph`); the analysis that feeds it does not. A component's steps and their commands (`Latti.Analysis.Compile`, `Link`, `ExtraSources`, `Preprocess`, `Autogen`, `Ghc`, `GhcStep`, `Component`, `Setting`, and `Latti.Action`) spell their paths as `FilePath`s, relative to the package's sources or absolute, and the inventory (`Latti.Analysis.Sources`) holds `SymbolicPath`s. `componentNodes` (`Latti.Export`) then roots each path the constructor is given, where it enters, from the unit's own roots (`rootStepPath`), and makes the others, most of a command's arguments, absolute (`stepFilePath`).

A path worked out a second time by its consumer is the mistake the constructor exists to prevent (§8, *the analysis declares artifacts*), and the per-module split (TASK-15) multiplies the places where it can be made. Every reader of the steps and of the inventory is Lattice's own code (`Latti.Export`, `Latti.Build`, `Latti.Analysis.*`), so nothing needs the spelled form: the analysis makes each path rooted where it makes it, a source under its package's sources, an output under its unit's directory, and a `SymbolicPath` of the unit converted where it enters, with its package's root.

The graph the analysis yields is still spelled for the build and rooted again for the Ninja export; that is TASK-130.

A preprocessor's invocation holds its arguments as text of its own until it is a command (TASK-45). Taken before that, this task leaves them as they are: an order, not a dependency.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The modules under `Latti.Analysis.` (`Autogen`, `Compile`, `Component`, `ExtraSources`, `Ghc`, `GhcStep`, `Link`, `Preprocess`, `Setting`, `Sources`) and `Latti.Action` hold rooted paths: `FilePath` or `SymbolicPath` appears in them only where one calls `Cabal-syntax` or inherited code that takes or gives one, and is converted there; a preprocessor's invocation keeps its arguments as text until it is a command (TASK-45)
- [ ] #2 `rootStepPath` and `stepFilePath` are gone from `Latti.Export`: `componentNodes` roots no step's path
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
