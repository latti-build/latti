---
id: TASK-160
title: Unit ids are hashed by Lattice's own code
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:45Z'
updated_date: '2026-12-01T13:07:05Z'
labels:
  - planning
  - project
dependencies: []
type: enhancement
ordinal: 127100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A unit's id is a hash over its package, its configuration and its dependencies' ids, computed by cabal-install's `hashedInstalledPackageId` (`Distribution.Client.PackageHash`) over inputs that `ProjectPlanning.packageHashInputs` gathers from the planner's node. It is the one part of a configured unit's identity that only inherited code can compute, so the elaboration cannot be replaced while it is.

The id names the unit's directory in the build directory and appears in the exports, so the oracle is that no id moves. Whether Lattice's own ids keep cabal's inputs is not decided here: the inputs and their encoding stay as they are, and only the code that computes them changes.

Who benefits: the replacement of the inherited elaboration, which then computes a unit's id from Lattice's own types.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A unit's id is computed by Lattice's own code, over the same inputs encoded the same way
- [x] #2 `Distribution.Client.PackageHash` is gone from `latti`
- [x] #3 No unit id moves: the exports and `plan.json` of this repository and of every `latti-projects` fixture are byte-identical
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Latti.UnitId: a record of the inputs that are hashed, the rendering and the id, the encoding cabal-install's.
2. Compare with PackageHash over enumerated inputs before switching (temporary), keeping the inherited ids as goldens.
3. The planner gathers the inputs (unitIdInputs); PackageHash and the normalised configuration go.
4. export-diff, latti-projects, build and test all, bootstrap export and check, README.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification:
- A temporary program compared renderPackageHashInputs and hashedInstalledPackageId with renderUnitIdInputs and hashedComponentId over 46 inputs (the base, each kind of component, each input away from its default, non-ASCII text in arguments and paths): all the same. Its ids are the goldens of the new test suite unitid.
- The Haddock options and package databases are not inputs: no code in latti sets packageConfigDocumentation, packageConfigHaddock* or projectConfigPackageDBs (rg over src and app), so they were always at the default, which the encoding leaves out.
- cabal build all, no warnings; cabal test all: 19 suites pass.
- bootstrap/export-diff.sh against TASK-159's latti: no difference in the exports of 10 projects (the JSON and Ninja plans of the repository and every fixture).
- cabal run latti-projects: all 9 projects ok.
- Bootstrap export rewritten (module lists); sh bootstrap/check.sh: the fixpoint holds.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Latti.UnitId computes a unit's id from UnitIdInputs (package, component, source hash, pkg-config names, dependency ids, compiler, ABI, platform, flags, configure arguments, build options, normalised program arguments, extra directories, program prefix and suffix), rendered and hashed as cabal-install's PackageHash did, so no id moves. The planner's unitIdInputs gathers them; Distribution.Client.PackageHash and normalisePackageConfiguration are gone; PackageSourceHash lives in HashValue. The test suite unitid pins 46 ids that cabal-install's code gave.
<!-- SECTION:FINAL_SUMMARY:END -->
