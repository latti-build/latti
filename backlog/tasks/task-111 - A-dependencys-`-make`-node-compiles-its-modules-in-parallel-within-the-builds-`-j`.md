---
id: TASK-111
title: >-
  A dependency's `--make` node compiles its modules in parallel, within the
  build's `-j`
status: To Do
assignee: []
created_date: '2026-11-24T08:12:39Z'
updated_date: '2026-11-30T09:13:08Z'
labels:
  - engine
dependencies: []
type: enhancement
ordinal: 183000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A dependency's component is one `ghc --make` (`DESIGN.md` §10), and `latti` runs it serially: no build sets a job count for a component (`buildNumJobs = mempty`, `latti/src/Distribution/Client/ProjectBuilding/SetupFlags.hs`), so `Latti.Export` hands the analysis `Serial` and `Latti.Analysis.Ghc` renders no `-j`. The engine runs up to `-j` actions at once, but a large dependency (`Cabal-syntax`, `Cabal`) compiles one module at a time while what depends on it waits; a cold build of this repository is about 850 seconds (`latti/README.md`, "What has been checked").

`DESIGN.md` §10 has the `--make` node use GHC's own `-j` and take its share of the engine's job semaphore (§11) through GHC's `-jsem`, as cabal-install does, so that the jobs of the build and the jobs inside each `--make` do not multiply. The engine's semaphore is an in-process `QSem` (`latti-engine/src/Latti/Engine/Scheduler.hs`), which GHC cannot join, and the `semaphore-compat` dependency is not among what `latti` took from cabal-install (`latti/README.md`, "What was taken from cabal-install, and what changed"). `Latti.Analysis.Ghc` renders `-jsem` for a `UseSem` flag that nothing sets.

The export carries no semaphore: `ninja` has its own job limit, which a `-j` inside each `--make` would multiply.

Who benefits: anyone waiting for a cold build, which every clone pays while there is no store.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A dependency's `--make` node runs with `-jsem`, naming a semaphore that the engine's job limit shares
- [ ] #2 During `latti build -j N`, the engine's running actions and the modules GHC compiles inside `--make` nodes together stay within N
- [ ] #3 A cold build of a large dependency (`Cabal-syntax`) is measured before and after, and the numbers are in the notes
- [ ] #4 With a compiler that has no `-jsem`, a `--make` node stays serial
- [ ] #5 The semaphore works on Linux and on Windows (`DESIGN.md` §14)
- [ ] #6 The JSON and Ninja exports are unchanged (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
