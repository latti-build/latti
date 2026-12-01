---
id: TASK-160
title: Unit ids are hashed by Lattice's own code
status: To Do
assignee: []
created_date: '2026-12-01T09:30:45Z'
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
- [ ] #1 A unit's id is computed by Lattice's own code, over the same inputs encoded the same way
- [ ] #2 `Distribution.Client.PackageHash` is gone from `latti`
- [ ] #3 No unit id moves: the exports and `plan.json` of this repository and of every `latti-projects` fixture are byte-identical
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
