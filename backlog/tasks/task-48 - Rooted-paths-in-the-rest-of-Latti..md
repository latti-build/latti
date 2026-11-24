---
id: TASK-48
title: Rooted paths in the rest of Latti.*
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:36Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
ordinal: 116000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
In `Latti.*` a path is a `Latti.Path.Rooted` (`CLAUDE.md`, "Paths carry their root"; `DESIGN.md` §8). The graph constructor has them; the rest of `Latti.*` holds `FilePath`s past the boundary (`latti/README.md`).

The analysis. It should make rooted paths itself. Today `componentNodes` roots, where it enters, each path of a step that the constructor is given, from the unit's own roots (`rootStepPath`), and makes the others absolute (`stepFilePath`); and `rootGraph` roots every path of the graph for the Ninja export by the deepest root it lies under (`rootIn`), because Cabal's code names the unit's build directory relative to the package, like its sources. The inventory (`Latti.Analysis.Sources`) leaves `SymbolicPath` with it; its reader is the vendored code, which would only turn rooted paths back.

The build. The graph a build runs is already a graph of `OsPath`s, made in one place from the graph as spelled (`planGraph`), and `Latti.Build` spells an edge again to run it; both conversions go when the analysis makes paths and the interpreter reads and writes by them.

The other modules that hold a `FilePath` past the boundary: `Latti.Build`'s interpreter, `Latti.ConcretePlan`, `Latti.Toolchain`, `Latti.Locking`, `Latti.Depfile`. A module that moves holds no `FilePath` afterwards (`DESIGN.md` §14): rooted paths within, and an `OsPath` where it meets the file system.

With them go the paths edited as `String`s: `Latti.Plan`'s `relativeOrSame`, which strips the root and a `/`; the prefix tests of `Latti.Export`; "is under" in `Latti.Export`, `Latti.Run` and `Latti.Path`. And `Latti.Depfile` reading the bytes of the files GHC writes paths in, of which `Latti.Build` decodes a makefile by the locale and an interface dump as UTF-8. And `Latti.Lock`'s `SourcePath`, a path as written, with `/` on every platform, and not a path of the platform.

`latti-hackage`'s store moves with `pubgrub-hs`'s copy, which it is kept in step with. The engine's own keys are TASK-49.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The analysis makes rooted paths itself: `componentNodes` roots no step's paths (`rootStepPath`, `stepFilePath`), and `rootGraph` roots no graph for the Ninja export (`rootIn`)
- [ ] #2 `Latti.Build`'s interpreter reads and writes by the analysis's paths: `planGraph`'s conversion and the edge spelled again to run it are gone
- [ ] #3 `Latti.Build`, `Latti.ConcretePlan`, `Latti.Toolchain`, `Latti.Locking` and `Latti.Depfile` hold no `FilePath`: rooted paths within, an `OsPath` where each meets the file system
- [ ] #4 No path is edited as a `String`: `relativeOrSame`, the prefix tests of `Latti.Export`, and "is under" in `Latti.Export`, `Latti.Run` and `Latti.Path`
- [ ] #5 `Latti.Depfile` reads the bytes of the files GHC writes paths in; no makefile is decoded by the locale, no interface dump as UTF-8
- [ ] #6 `Latti.Lock`'s `SourcePath` is a path as written, with `/` on every platform
- [ ] #7 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
