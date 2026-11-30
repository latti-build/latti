---
id: TASK-57
title: With a lock that fits, resolution is read from the lock and not computed again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:11:38Z'
labels:
  - planning
  - solver
dependencies:
  - TASK-55
priority: medium
type: enhancement
ordinal: 125000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Resolution is a task of planning's second stage (`DESIGN.md` §8): its value is what `latti.lock` records, read from the lock when the lock fits the workspace and solved otherwise. In `latti` it is a phase of the inherited `ProjectPlanning` (`phaseRunSolver`), in IO, on every run: the lock is read, the pinned revisions are looked up and the plan is built from them again, whether or not anything changed.

This is the case every no-op run takes, a lock that fits. There the index is read only for the versions the lock pins, by Lattice's own `Latti.IndexByVersion` (`pinnedSourcePackages`), so no inherited reader stands between the stage and a task. The case that solves reads the whole index through the inherited `IndexUtils`, and is TASK-138.

Resolution is the first task to read the lock and the registers, so they become inputs here: the lock's file, and the compiler, the target platform and the flag assignment. The toolchain's probe as an input of its own is TASK-56; whichever of the two is first gives the register its key. The lock is written from the task's value by the command, never by the task. `latti/README.md` ("The inherited code reads the model through a rendered description") names this task as part of what the planner's node waits for.

Depends on TASK-55: `latti` keeps a planning session between runs, and has the oracle to which this adds the lock.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With a lock that fits, resolution is a planning task whose value is what the lock records, and a no-op run computes no task of it
- [ ] #2 The lock, and the compiler, the target platform and the flag assignment, are inputs of planning
- [ ] #3 The lock is written from the task's value by the command, not by the task
- [ ] #4 The oracle in `latti-projects` edits `latti.lock`, and the plan brought up to date equals the plan made with no traces
- [ ] #5 With no lock, or with one that does not fit, the plan and the lock written are what they were
- [ ] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
