---
id: TASK-158
title: Target selection, pruning and the lock read the configured units
status: Done
assignee: []
created_date: '2026-12-01T09:30:18Z'
updated_date: '2026-12-01T10:24:52Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 124000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Seven `Latti.*` modules read cabal-install's plan: target selection (`Latti.Targets`), the lock writer (`Latti.Locking`), the default executable of `latti run` (`Latti.Run`), `Latti.Plan`, `Latti.ConcretePlan`, `Latti.Orchestration` and the conversion itself (`Latti.Unit.Planned`). Everything after them already reads Lattice's configured unit (`Latti.Unit`): the concrete plan, the providers, the analysis, the exports, the build and `plan.json`. So the planner's node, `ElaboratedConfiguredPackage`, is still what the commands are written against, and the configured target graph cannot become a planning task whose value is Lattice's own (TASK-58), nor can the inherited elaboration be replaced, while anything past planning still needs it.

Who benefits: whoever works on planning, who then has one representation of a configured unit past the planner, and the tasks that replace the inherited elaboration, which then have a single boundary to keep.

The conversion stays where planning ends: the inherited planner still builds the units here, and the pruning to targets reads the units it gives.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Target selection, the pruning of the plan to the selected targets, the default executable of `latti run` and the writing of `latti.lock` read the configured units (`Latti.Unit`) and their edges
- [x] #2 The inherited plan is converted to configured units once, where planning ends, and no `Latti.*` module but that conversion names `ElaboratedConfiguredPackage` or `ElaboratedInstallPlan`
- [x] #3 The messages of target selection are unchanged, and the test suites that pin them pass
- [x] #4 The lock written for this repository and for every `latti-projects` fixture is byte-identical
- [x] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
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
1. `Latti.Unit`: a unit carries what pruning and target selection read off the planner's node: the optional stanzas the configuration requests and those the resolution has dependencies for, whether it is canonical (not an instantiation), and, for a whole-package unit, the components that depend on the package's own library. The plan of units, `UnitPlan` (`GenericInstallPlan InstalledPackageInfo Unit`), is the configured target graph past planning.
2. `Latti.Unit.Planned.plannedUnits`: the inherited plan converted once, at the end of `rebuildInstallPlan`. `planProject` returns the `UnitPlan`.
3. `Latti.Prune` (new): the pruning to targets on units, ported from `pruneInstallPlanToTargets` (roots, the two passes, sticky stanzas, the targets that reverse dependencies need). The whole-package unit's derived fields (libraries, tools, Setup libraries, neighbours, registration) are recomputed in one place in `Latti.Unit` when its parts or targets change. The inherited pruning goes.
4. `Latti.Targets` indexes the units (`availableTargets` ported onto units); `Latti.Locking.lockFromPlan`, `Latti.Run`, `Latti.Plan.withTestTargets`, `Latti.Orchestration` and `Latti.ConcretePlan.concretise` read the `UnitPlan`.
5. Checks: `cabal build all`, `cabal test all`, `latti-projects`, `bootstrap/export-diff.sh OLD NEW` (exports and `plan.json`), locks unchanged, `mise run bootstrap-check`; `latti/README.md` updated where it names the node's readers.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification, against a latti built from the parent revision (OLD):
- cabal build all, no warnings; cabal test all: 16 suites pass.
- bootstrap/export-diff.sh OLD NEW: no difference in the exports of 10 projects.
- latti lock --offline in a fresh copy of every fixture with OLD and NEW: the 7 locks written are byte-identical; custom-no-setup and relax write none with either, with the same output. The repository's own lock passes latti lock --locked with NEW.
- .latti/cache/plan.json of the 7 fixtures that plan: identical between OLD and NEW.
- No test suite pins the messages of target selection, so they were compared directly: 24 invocations of build, test, run and plan with --dry-run (unknown package, unknown component, a non-workspace package, a test suite named for build, an executable named for test, latti run's default executable and a library given to it, verbose plans of the backpack, custom, hooks, configure, discovered and preprocessed fixtures) print the same and exit the same under OLD and NEW, but for the names of the toolchain probe's temporary files.
- cabal run latti-projects: all 9 projects ok.
- sh bootstrap/check.sh: the fixpoint holds after the export is rewritten (the module lists gain Latti.Prune). mise run bootstrap-check fails in the sandbox before reaching the script, as mise cannot write its state; the script it runs was run directly.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Past planning, latti reads Lattice's configured units only. rebuildInstallPlan converts the planner's plan to the configured target graph (Latti.Unit.UnitPlan) once, where planning ends, and target selection (Latti.Targets, with availableTargets ported onto units), the pruning to targets (Latti.Prune, the two passes of pruneInstallPlanToTargets ported onto units), the lock writer (Latti.Locking), latti run's default executable, latti plan and concretise read it. A unit now carries what those read off the node: the stanzas requested and available, whether it is canonical, and a whole-package unit's components that depend on its own library; Latti.Unit recomputes a whole-package unit's dependencies, edges and registration in one place (setParts, setTargets). The inherited availableTargets, pruneInstallPlanToTargets and onTargets are gone from ProjectPlanning (about 620 lines). Exports, plan.json, locks and the messages of target selection are unchanged. No test suite pins those messages; they were checked by running OLD and NEW side by side.
<!-- SECTION:FINAL_SUMMARY:END -->
