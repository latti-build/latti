---
id: TASK-166
title: One command measures a no-op `latti build` of this repository
status: To Do
assignee: []
created_date: '2026-12-01T14:34:02Z'
updated_date: '2026-12-02T05:46:48Z'
labels:
  - no-op
  - repo-ci
milestone: m-7
dependencies: []
priority: high
type: chore
ordinal: 125600
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Five tasks measure a no-op `latti build` before and after their change, by time, by instructions (`perf stat -e instructions:u`) and by allocation, with the index state: TASK-60, TASK-70, TASK-73 and TASK-130, and TASK-16 for the trace database. Several say the baseline in `latti/README.md` predates the configured unit and is to be retaken first "with the same commands", and nothing holds those commands. Numbers taken by hand, with a different warm-up, target or run count each time, cannot be compared across tasks, and the milestone "A no-op build plans nothing" is judged by them.

Who benefits: whoever works on planning or the engine, who then reads a measurement taken the same way as the one before it, and can compare two `latti` executables in one run, as `mise run export-diff` compares their exports.

Only the no-op is measured. An edit to one `.cabal` file, to the project file or to the lock, or a source file added, are worth measuring once a unit's analysis is a planning task (TASK-59); until then each of them plans everything after the workspace stage again, and all would measure the same thing.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A `mise` task measures, on this repository, a no-op `latti build latti:exe:latti` and a no-op `latti build`: wall time over several runs after a warm-up (median and spread), instructions (`perf stat -e instructions:u`), and allocation and maximum residency (`+RTS -s`)
- [ ] #2 It prints the index state of `latti.lock` and the sizes of the planning database and of the traces, and fails when the build it measures runs an action
- [ ] #3 Given two `latti` executables, it measures both in one run and prints them side by side
- [ ] #4 Without `perf`, it says so and reports the rest
- [ ] #5 `latti/README.md` names the command beside the no-op numbers it gives
- [ ] #6 The no-op numbers in `latti/README.md` are retaken with it, as the baseline that TASK-58, TASK-59 and TASK-60 are measured against
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
