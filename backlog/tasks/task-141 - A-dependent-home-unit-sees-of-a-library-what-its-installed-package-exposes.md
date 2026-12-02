---
id: TASK-141
title: A dependent home unit sees of a library what its installed package exposes
status: To Do
assignee: []
created_date: '2026-11-30T09:05:09Z'
updated_date: '2026-12-02T03:59:21Z'
labels:
  - session
milestone: m-11
dependencies:
  - TASK-81
type: enhancement
ordinal: 149200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A home unit is loaded from its source, so a dependent home unit sees every module of it. An import of a module the library keeps in `other-modules` typechecks in the editor and fails `latti build`; a module the library reexports is found by the build and not in the editor. Someone reading the editor's diagnostics should see what the build would say.

GHC takes this per home unit: `-hidden-module` for each module a library does not expose, `other-modules` and autogen modules among them, and `-reexported-module` for each of its `reexported-modules`, so that a dependent home unit sees what an installed package would expose (`DESIGN.md` §13, "Unit files"). Both need GHC 9.4.

What exists. `Latti.Analysis.Ghc` renders neither argument. The unit files of `latti ide hie-bios` (TASK-81) are rendered from the unit (`Latti.Unit`), which holds a library's exposed modules (`libraryExposedModules`) and each component's other modules (`buildOtherModules`). A library's reexports are in the package model (`reexportedModules` in `Latti.Package`, of `latti-package`) and not in the unit.

No fixture has two workspace packages, a sublibrary imported with `PackageImports`, or `reexported-modules`. For a sublibrary, `-this-package-name` is the package name the unit's provider registers it under, which only such a fixture checks.

Depends on TASK-81: the unit files these arguments go into, and the helper the criteria are observed through.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Unit files have `-hidden-module` for each module a library does not expose, `other-modules` and autogen modules among them, and `-reexported-module` for each reexport; a test in `cabal test` renders each and checks the arguments
- [ ] #2 A module the test suite imports from the library's `other-modules` fails `ghc --make -fno-code` with the session's arguments, as it fails `latti build`
- [ ] #3 A new fixture, `multi`: two packages, one importing the other with `PackageImports`, a sublibrary, and `reexported-modules`; `latti ide hie-bios` gives one session, and `ghc --make -fno-code` with it succeeds
- [ ] #4 A sublibrary's `-this-package-name` is the package name its record registers, and a module of `multi` imports the sublibrary with `PackageImports`
- [ ] #5 No action's command has the new arguments: the exports are unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
