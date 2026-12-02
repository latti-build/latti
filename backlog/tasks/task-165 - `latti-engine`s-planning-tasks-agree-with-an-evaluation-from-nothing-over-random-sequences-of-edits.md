---
id: TASK-165
title: >-
  `latti-engine`'s planning tasks agree with an evaluation from nothing over
  random sequences of edits
status: To Do
assignee: []
created_date: '2026-12-01T14:33:54Z'
updated_date: '2026-12-02T03:59:23Z'
labels:
  - engine
  - planning
milestone: m-7
dependencies: []
priority: medium
type: chore
ordinal: 125700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A kept planning session is correct when, whatever happened before, a demand gives what an evaluation from nothing gives. What checks it today is a set of chosen cases: `latti-engine`'s `task` suite over toy keys (TASK-54, TASK-151), and `latti-projects`' `PlanAfterEdit` steps, each one edit on one fixture compared with a plan made from nothing (`DESIGN.md` §8, "The oracle is a plan made from nothing"). The bugs of incremental evaluation live in sequences: a key a trace names that a later edit stops naming, a failure kept past the edit that removed its cause, a cancelled demand recorded as an outcome (TASK-151 was one, found by hand). Each stage that becomes planning tasks (TASK-58, TASK-59) adds keys per package and per unit, and with them more of these paths.

Who benefits: whoever changes `Latti.Engine.Task` or moves a stage of planning onto it, who then has a check that searches the sequences instead of a list that names some of them. The check is of the engine's semantics, over a toy world in the engine's own suite; it is not an integration harness for `latti`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A model-based property in `latti-engine`'s `task` suite generates sequences of steps over a toy world (a file's contents changed, a file created or deleted, a directory's listing changed, a key demanded) and, after every demand, compares the session kept from the step before, its database written and read back as between two runs, with an evaluation of the same world from nothing: the same value, or the same failure
- [ ] #2 The toy tasks include one whose second round is named by a value of its first, so that an edit stops naming a key a trace holds, and one that computes the same value after an edit to its inputs
- [ ] #3 Some inputs and tasks fail in some states of the world: the kept session reports the failure the evaluation from nothing reports, and once an edit removes its cause, the next demand gives the value the evaluation from nothing gives
- [ ] #4 A step may cancel a demand while it runs, and the demand after it agrees with the evaluation from nothing
- [ ] #5 A failing sequence is shrunk to a minimal one and printed with the seed that reruns it
- [ ] #6 `cabal test latti-engine` runs the property at its default number of cases in under a minute
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
