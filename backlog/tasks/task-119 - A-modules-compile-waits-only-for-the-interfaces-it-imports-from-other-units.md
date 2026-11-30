---
id: TASK-119
title: A module's compile waits only for the interfaces it imports from other units
status: To Do
assignee: []
created_date: '2026-11-30T09:05:01Z'
updated_date: '2026-11-30T09:19:07Z'
labels:
  - module-graph
milestone: m-5
dependencies:
  - TASK-15
  - TASK-62
type: enhancement
ordinal: 64500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With a compile per module (TASK-15), a module of a workspace package still reads its closure whole: the closure node's outputs and the stamp of every unit of the closure. So it waits for the archive, the shared library and the installs of a unit whose interfaces are already written, and it runs again when only an upstream unit's objects changed (`latti/README.md`, "A workspace component's compile reads its closure whole").

`DESIGN.md` §8 ("What a dependent reads of a unit") has a module read the interfaces it imports from other units, and a unit's stamp only when it runs splices, which load the unit's library. That lets a dependent's modules compile while the dependency links, and carries early cutoff across a unit's boundary. Under `ghc -M`, which does not say whether a module runs splices, every module of a workspace package is taken to (§10).

Who benefits: anyone building a workspace of several packages, where an edit upstream runs every module downstream again.

Depends on TASK-15: without a compile per module there is no node to give these inputs to.
Depends on TASK-62: the module graph must name the interfaces a module imports from other units, and whether it runs splices.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace module's compile names as inputs the interfaces it imports from other units, and a unit's stamp only when `TemplateHaskell` or `QuasiQuotes` is on for the module; the JSON and Ninja exports show it
- [ ] #2 An edit that changes only the objects of an upstream unit runs no compile of a downstream module without splices
- [ ] #3 An edit that changes the interface of an upstream module runs the compiles of the downstream modules that import it, and no other downstream compile
- [ ] #4 Under the `ghc -M` discovery edge every module of a workspace package reads the stamps, as a module with splices does
- [ ] #5 The `ghc -M` fallback passes `-include-pkg-deps` for the imports, and has every module run splices
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
