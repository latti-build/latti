---
id: TASK-168
title: Units are made from the resolution without cabal-install's solver plan
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T22:40:16Z'
updated_date: '2026-12-02T01:37:18Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The resolution (`Latti.LockedPlan`, from the lock or from what `Latti.Solve` decided) is turned into the configured units in two steps. `planFromResolution` works out each package's flags, stanzas and edges per component, in their namespaces, and puts them in cabal-install's `SolverInstallPlan` of `SolverPackage`s and `InstSolverPackage`s, checked by cabal-install's `validateSolverResult`; the construction of the units (TASK-162) then reads that plan through `InstallPlan.fromSolverInstallPlan`. The container is there only because the inherited elaboration read it: the edges in it are Lattice's, and the solver it is named after is not cabal-install's (`Latti.Solve`).

Who benefits: whoever works on planning, who then has one representation of the resolved packages, Lattice's own, between the resolution and the units (`DESIGN.md` §5, §8); and a planning task per package (TASK-58), whose input is then a value of Lattice's own types.

It is taken after TASK-162, whose code it changes the input of; on the inherited elaboration it would change code that TASK-162 deletes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `planFromResolution` gives Lattice's own resolved packages: each one's source, flags, stanzas and edges per component, and the namespaces each is reached in
- [x] #2 `SolverInstallPlan`, `SolverPackage`, `InstSolverPackage` and `InstallPlan.fromSolverInstallPlan` are gone from `latti`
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
1. Latti.Resolved: the resolved plan as Lattice's own types: each package built from source (its source, flags, stanzas, library and tool edges per component, the namespaces it is reached in) and each installed with the compiler (its info and the installed packages it depends on); an edge names a package built from source by id or an installed one by unit id, ordered as before so that edge lists sort the same. With it: the namespaces, the library closure, the dependency order, and the checks validateSolverResult made that construction does not already guarantee (no cycle; one instance of a name in the library closure of the roots and of each Setup's dependencies).
2. Latti.LockedPlan.planFromResolution builds a ResolvedPlan; planFromLock, installedInMain and canonicalOrder read it.
3. Latti.Unit.Make folds the resolved plan in dependency order itself; the ways closure and the Setup's Cabal version read the resolved plan (SetupPolicy loses NonSetupLibDepSolverPlanPackage; checkCustomSetup reads it).
4. Delete SolverInstallPlan, SolverPackage, InstSolverPackage, ResolverPackage, SolverId, validateSolverResult and InstallPlan.fromSolverInstallPlanWithProgress; update the Lock test.
5. Evidence: locks for the repository and every fixture byte-identical, export-diff against the post-TASK-162 build, tests, latti-projects, bootstrap-check; README.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification on the final build:
- cabal build all: no warnings. cabal test all: 21 suites pass; lock has 106 cases, 4 new for planProblems (a cycle through a workspace package's test suite; an installed package needing another version of one built from source; two installed versions, one needing the other, allowed; the same with neither needing the other, refused).
- export-diff against the post-TASK-162 latti: no difference in the exports of 10 projects.
- Locks: for the repository and every fixture, the lock rewritten from the committed one and the lock solved from none are byte-identical between the two binaries; the repository's equals the committed lock. custom-no-setup and relax write none with either, failing the same way.
- latti-projects: all 9 projects ok.
- bootstrap/export.sh rewrote the export (module list only); bootstrap/check.sh reports the fixpoint. mise run bootstrap-check itself could not start in the sandbox (mise.local.toml: read-only file system), so check.sh was run directly, which is what the task runs.
- rg finds none of SolverInstallPlan, SolverPackage, InstSolverPackage, ResolverPackage, SolverId, validateSolverResult or fromSolverInstallPlan in latti/ outside the README's lists of what was removed.
Decisions: the duplicate-version check keeps cabal's keying (a package built from source is one instance; an installed library is keyed by name and library, as its munged name was) and its exception for two instances where one depends on the other, so that no plan is refused or accepted differently. Its messages and the cycle's are now one plain line each, not validateSolverResult's internal-error block. The library-ways closure starts from the packages built from source only; an installed package's seed could not change the answer for any unit.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The resolved plan is Lattice's own. Latti.Resolved holds it: each package built from source (its source, flags, stanzas, the packages each component and its Setup depend on, and the namespaces it was reached in) and each installed with the compiler (the installed packages it depends on); an edge (Ref) names one or the other and sorts as SolverId did, since the configure arguments of a Setup package follow that order. planFromResolution builds it in place of a SolverInstallPlan, and the namespaces come from it rather than beside it. Latti.Unit.Make folds it in dependency order itself; the library ways and the Setup's Cabal version read its library closure (SetupPolicy loses NonSetupLibDepSolverPlanPackage). Of validateSolverResult's checks, the two the construction of the edges does not already rule out are kept in planProblems: packages that depend on each other, and a library at two versions in a set linked together. SolverInstallPlan, SolverPackage, InstSolverPackage, ResolverPackage, SolverId, validateSolverResult and InstallPlan.fromSolverInstallPlanWithProgress are deleted (about 1,100 lines removed, 460 added). Locks and exports are byte-identical; tests, latti-projects and the bootstrap fixpoint pass; the export changes only in its module list. latti/README.md is updated (the resolved plan, the removed modules, the module rows and counts). Follow-up: TASK-58, whose per-package input can now be a ResolvedPackage.
<!-- SECTION:FINAL_SUMMARY:END -->
