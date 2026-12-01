---
id: TASK-158
title: Target selection, pruning and the lock read the configured units
status: To Do
assignee: []
created_date: '2026-12-01T09:30:18Z'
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
- [ ] #1 Target selection, the pruning of the plan to the selected targets, the default executable of `latti run` and the writing of `latti.lock` read the configured units (`Latti.Unit`) and their edges
- [ ] #2 The inherited plan is converted to configured units once, where planning ends, and no `Latti.*` module but that conversion names `ElaboratedConfiguredPackage` or `ElaboratedInstallPlan`
- [ ] #3 The messages of target selection are unchanged, and the test suites that pin them pass
- [ ] #4 The lock written for this repository and for every `latti-projects` fixture is byte-identical
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
