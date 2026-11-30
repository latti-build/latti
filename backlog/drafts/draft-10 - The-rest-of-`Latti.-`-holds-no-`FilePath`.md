---
id: DRAFT-10
title: The rest of `Latti.*` holds no `FilePath`
status: Draft
assignee: []
created_date: '2026-11-30T09:05:19Z'
updated_date: '2026-11-30T09:14:18Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
In `Latti.*` a path is a rooted path within and an `OsPath` where it meets the file system, a process or a renderer (`CLAUDE.md`, "Paths carry their root"; `DESIGN.md` §14, *Paths, text and order*). The analysis and the graph (TASK-48, TASK-130), the files GHC writes paths in (TASK-131) and the lock's path (TASK-132) have their tasks. The other modules that name `FilePath`, with the lines that do (counted with `rg` on 2026-11-30): `Latti.ConcretePlan` 21, `Latti.Toolchain` 11, `Latti.Workspace` 10, `Latti.Unit` 8, `Latti.Locking` 7, `Latti.Analysis` 7, `Latti.Export.Json` 5, `Latti.ProjectFile` 4, `Latti.Directories` 4, `Latti.Tarball` 3, `Latti.Run` 3, `Latti.Package.Read` 3, `Latti.Plan` 2, `Latti.PackageDescription` 2, and one each in `Latti.Update`, `Latti.Unit.Model`, `Latti.Root`, `Latti.ResponseFile`, `Latti.Provider`, `Latti.Orchestration`, `Latti.Logger`, `Latti.IndexByVersion` and `Latti.DerivedIndex`; and `latti-hackage`'s store, which moves with `pubgrub-hs`'s copy.

With them go the paths edited as `String`s: `Latti.Plan`'s `relativeOrSame`, which strips the root and a `/`; "is under" in `Latti.Export` (`isUnder`), `Latti.Export.Ninja` and `Latti.Run` (`contains`).

Left coarse on purpose. It is cut into tasks by group of modules once the graph holds rooted paths, each ending with its modules off the list of the CI check (TASK-93). The end state of the whole is that list holding only the modules that call `process` or `Cabal-syntax`.
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
