---
id: TASK-55
title: A second run reads the workspace from its traces
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:11:37Z'
labels:
  - planning
dependencies:
  - TASK-54
priority: high
type: enhancement
ordinal: 123000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Planning's first stage, the workspace, is planning tasks (`Latti.Workspace`): the project file and each workspace `.cabal` file are read through the engine. `latti` runs them in a session that nothing outlives, so the project file and every workspace `.cabal` file are parsed on every invocation, and nothing in `latti` uses the engine's traces of planning tasks.

This is the first stage brought up to date and not made: `latti` keeps the planning session between runs, and a run whose project file and `.cabal` files stand computes no task of the stage. It is also where the oracle of `DESIGN.md` §8 starts ("The oracle is a plan made from nothing"): once a plan is brought up to date, something has to check that it is the plan a run with no traces makes. `latti-projects` holds that check, and each later stage that becomes tasks adds the inputs it reads to it.

`latti`'s own version is an input of every planning task (`DESIGN.md` §11), so a new `latti` plans from nothing.

Depends on TASK-54: the traces and the kept values of planning tasks are the engine's.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti` keeps the planning session between runs, and a second run over an unchanged project computes no task of the workspace stage
- [ ] #2 An edit to one workspace `.cabal` file reads that package again and no other
- [ ] #3 A run by a `latti` of another version computes every task
- [ ] #4 `latti-projects` edits the project file and a workspace `.cabal` file, and compares the JSON and Ninja exports of the plan brought up to date with those of a plan made with no traces
- [ ] #5 A difference fails the suite and names the input that was edited
- [ ] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
