---
id: TASK-53.1
title: The unit type, and the plan after planning in units
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T09:19:04Z'
updated_date: '2026-11-24T09:55:10Z'
labels:
  - planning
dependencies: []
parent_task_id: TASK-53
type: enhancement
ordinal: 190000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The first step of TASK-53. Everything after planning reads a unit through `ConcreteUnit`'s `unitPlan`, an `ElaboratedConfiguredPackage`: the concrete plan, the providers, the analysis, the Setup flags, the exports, the build, `latti run` and `plan.json`. The unit is made once from the pruned plan, and those readers read it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `Latti.Unit` is the configured unit: its identity, source, setup, profile, edges and targets, made from a node of the plan and the configured package model
- [x] #2 The concrete plan holds units; no module after planning reads an `ElaboratedConfiguredPackage`
- [x] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked against the executable of main at de6adc6: `sh bootstrap/export-diff.sh OLD NEW` reports no difference in the exports of 9 projects. `cabal build all` and `cabal test all`: 14 suites pass. `cabal run latti-projects`: with-split, backpack, configure, discovered, preprocessed, custom, hooks and custom-no-setup are ok. The committed export is rewritten for the two new modules (`build.ninja` and latti's registration record), and `bootstrap/check.sh`, run in a copy of the tree, reports the fixpoint.

After the step, `ElaboratedConfiguredPackage` is named outside the planner by `Latti.Unit.Planned`, which reads the unit off it, and by the three readers of the plan before it is pruned: `Latti.Locking`, `Latti.Targets` and `Latti.Run`'s choice of a default executable.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`Latti.Unit` is the configured unit as a value of Lattice's own: identity, scope (a component, or the package whole with its per-component dependencies and stanzas), flags, Backpack links, source, how its phases run, profile, edges, targets and whether it registers. `Latti.Unit.Planned.plannedUnit` reads it off a node of the pruned plan inside `concretise`, and `ConcreteUnit` holds it (`unitConfigured`) in place of the planner's node. The provider, the analysis record, the Setup flags, the program db, the generated files, the exports, the build, `latti run`, the plan and failure reports and `plan.json` read the unit. `queryPkgConfig` takes descriptions, so `Latti.ConcretePlan` names the planner's plan only where it is converted.

The unit still carries the rendered `PackageDescription` for the inherited code (Backpack configure, the `LocalBuildInfo`, Setup flags). The assertions `SetupFlags` made on the planner's node went with it; an optimised build never ran them.

Exports byte-identical; tests, `latti-projects` and the bootstrap fixpoint pass.
<!-- SECTION:FINAL_SUMMARY:END -->
