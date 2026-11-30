---
id: TASK-120
title: A library's registration record is written by Lattice's own code
status: To Do
assignee: []
created_date: '2026-11-30T09:05:02Z'
updated_date: '2026-11-30T09:12:52Z'
labels:
  - toolchain
dependencies: []
type: enhancement
ordinal: 70500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A library's registration record, the entry of its unit's package db, is made by inherited Cabal code: `Latti.Provider` takes it from `Distribution.Simple.Register` (`unitInstalledPackageInfo`) over the `LocalBuildInfo` it projects, and `Latti.Export` makes it relocatable with `relocatableRecord` (`latti/src/Latti/Provider.hs`, `latti/src/Latti/Export.hs`). The record is one of the readers that keep the rendered `PackageDescription` and the `LocalBuildInfo` alive after planning (`latti/README.md`, "The inherited code reads the model through a rendered description").

`DESIGN.md` says what a record holds: every path `${pkgroot}`-relative and nothing pointing into a source tree (§9), the `abi` field empty (§8, the *register* entry of "The action vocabulary"). A unit's own data (`Latti.Unit`) has what a record is made from.

Who benefits: the maintainers, who can then remove `Register` and one reader of `LocalBuildInfo`, and anyone who later changes what a unit hands its dependents, which is then a change to Lattice's code.

The oracle is that no record moves.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The registration record of every library unit built in-library is rendered by `Latti.*` code from the unit, and no `Latti.*` module imports `Distribution.Simple.Register`
- [ ] #2 The records are byte-identical to the ones written before, on this repository and on the `latti-projects` fixtures, a Backpack unit and a Configure unit among them
- [ ] #3 The JSON and Ninja exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #4 A Custom or Hooks unit keeps the record its Setup writes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
