---
id: TASK-171
title: >-
  A change to one package configures that package's units and its dependents,
  and no other
status: To Do
assignee: []
created_date: '2026-12-02T04:00:08Z'
updated_date: '2026-12-02T05:46:46Z'
labels:
  - planning
  - project
dependencies:
  - TASK-58
priority: medium
type: enhancement
ordinal: 128500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With the configured units one kept value (TASK-58), a change to any input of the stage makes every unit again: one flag of one package in the project file's `constraints:`, and the units of every package of the plan are configured again, about a hundred for this repository, and every stage after them is asked whether its input changed.

`Latti.Unit.Make` makes the units of one package from that package's resolution, its configuration, its model and its dependencies' units, which is what a task per package computes. As a task per package, a change to one package configures that package, and a dependent only when the units it reads of that package changed: a task whose value has the digest it had leaves its dependents standing (`Latti.Engine.Task`, early cutoff).

Who benefits: whoever edits a workspace package's `.cabal` file or a flag, whose next plan then costs that package and its dependents; and the stages after this one, which are asked about fewer units.

Depends on TASK-58: the units are a kept task's value, with a codec; this gives each package a key of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Each package's units are the value of a planning task of their own, which reads that package's resolution, its configuration, its model and its dependencies' units
- [ ] #2 A change to one package's flags configures that package's units again, and those of the packages that read a unit it changed, and no other; a test names the tasks that were computed
- [ ] #3 A change to a package's inputs that leaves its units equal configures none of its dependents again, and a fixture has both kinds of change
- [ ] #4 The oracle in `latti-projects` changes a flag in the project file's `constraints:`, and the plan brought up to date equals the plan made with no traces
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
