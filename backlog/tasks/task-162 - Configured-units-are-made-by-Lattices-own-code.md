---
id: TASK-162
title: Configured units are made by Lattice's own code
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:58Z'
updated_date: '2026-12-01T23:41:30Z'
labels:
  - planning
  - project
milestone: m-7
dependencies:
  - TASK-158
priority: medium
type: enhancement
ordinal: 126500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The configured units are made by the inherited `ProjectPlanning`: `elaborateInstallPlan` attaches cabal-install's layers to each package of the resolved plan (what the solver decided, the project's configuration applied to it, then per component its dependencies, its id and its linking) and gives an `ElaboratedInstallPlan` of `ElaboratedConfiguredPackage`s, about 3,000 lines with `ProjectPlanning.Types` and `InstallPlan`, which `Latti.Unit.Planned` then converts to Lattice's configured units (`Latti.Unit`).

Who benefits: whoever works on planning, who then has one representation of a configured unit, made in one place from the resolved packages, the configuration and the package models (`DESIGN.md` §8); every later change to how units are made, which no longer has to go through cabal-install's types; and a planning task per package (TASK-58), which computes one package's units from its resolution, its configuration, its model and its dependencies' units.

The component graph, the unit ids, and Backpack's includes, linking and instantiation are Lattice's already (TASK-159, TASK-160, TASK-163, TASK-164, TASK-161); this task makes the units with them. The resolved plan it starts from stays the `SolverInstallPlan` that `Latti.LockedPlan` builds from the resolution; replacing that container is TASK-168.

Depends on TASK-158: the inherited plan's types can go only when nothing past planning reads them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `ElaboratedConfiguredPackage`, `ElaboratedInstallPlan`, `ProjectPlanning`'s elaboration and `Latti.Unit.Planned` are gone from `latti`
- [x] #2 A package's units are made by Lattice's own code from its resolved package, the project configuration, its model and its dependencies' units
- [x] #3 The lock written for this repository and for every `latti-projects` fixture is byte-identical
- [x] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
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
1. Latti.Unit.Profile: the project configuration applied to one package (option layers, library ways closed over dependents, build options adjusted with their warnings, program arguments and their normalisation, stanzas requested), giving the unit's Profile.
2. Latti.Unit.Make: from the resolved plan (still a SolverInstallPlan, TASK-168), each package's model configured, its component graph, a unit per component (includes, id, linking) or one for the package whole, folded in dependency order over the dependencies' units; then instantiation over units with Latti.Instantiation. The unit carries its module shape (backpackShape), which dependents link against.
3. ProjectPlanning keeps rebuildProjectConfig and rebuildInstallPlan, which call makeUnits; the elaboration, ProjectPlanning.Types' elaborated types and Latti.Unit.Planned go.
4. Evidence: a temporary guard compares every field of every unit, old against new, over export-diff, latti-projects and a Backpack scratch project; then removed. Locks compared for the repository and every fixture, kept and solved fresh. Tests, bootstrap export and fixpoint, README.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification on the final build (guard removed):
- cabal build all: no warnings. cabal test all: 21 suites pass.
- export-diff against the post-TASK-161 latti: no difference in the exports of 10 projects.
- Locks: for the repository and every fixture, both the lock rewritten from the committed one and the lock solved from none are byte-identical between the two binaries (custom-no-setup and relax write none with either).
- Backpack scratch project with 19 units, including instances: JSON and Ninja plans identical.
- latti-projects: all 9 projects ok.
- bootstrap/export.sh rewrote the export (module list changed); check.sh reports the fixpoint.
- While the old elaboration was still present, a guard compared every field of every unit, old against new, and called error on any difference. It never fired over export-diff, latti-projects or the Backpack project.
The provider still links each unit a second time (Latti.ComponentBuildInfo), as it did after TASK-161; that is not removed here.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Configured units are made by Lattice's own code. Latti.Unit.Make folds the resolved plan straight into Latti.Unit nodes: each package's model configured once, its profile (Latti.Unit.Profile: option layers, library ways closed over dependents, build options adjusted to the compiler with their warnings, program arguments and their normalisation), then one unit per component (includes, id, mix-in linking) or one for a package built whole, then the units of Backpack instances. A unit now carries its module shape (Backpack.backpackShape; backpackOpen is derived from it), because a dependent's linking needs it. ElaboratedConfiguredPackage, ElaboratedInstallPlan, the elaboration in ProjectPlanning and Latti.Unit.Planned are deleted (about 2,600 lines removed, 1,360 added). ProjectPlanning keeps rebuildProjectConfig and rebuildInstallPlan; ProjectPlanning.Types keeps ElaboratedSharedConfig and SetupScriptStyle. makeUnits no longer takes the pkg-config db: only the names were hashed. The units are unchanged: a temporary field-by-field guard never fired, and the locks and exports are byte-identical. latti/README.md's 'The plan node' section is now 'The configured units', and the module rows and sizes are updated. Follow-ups: the input is still cabal-install's SolverInstallPlan (TASK-168); the provider's second linking remains.
<!-- SECTION:FINAL_SUMMARY:END -->
