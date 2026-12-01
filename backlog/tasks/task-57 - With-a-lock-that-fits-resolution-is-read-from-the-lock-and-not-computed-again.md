---
id: TASK-57
title: With a lock that fits, resolution is read from the lock and not computed again
status: In Progress
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T09:19:52Z'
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

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Registers in a new `Latti.Resolution`: the compiler, the target platform and the installed packages, as inputs whose content is the toolchain's probe (digested from their serialised form) and passed in as `runningLatti` is. The probe and its memo stay; TASK-56 makes the probe itself an input. The flag assignment register: the project's constraints, flags and allow-newer/allow-older, from the project file (stage 1) and the command line.
2. `LockContents`: `latti.lock`'s bytes under a fixed name, as the project file is.
3. `PinnedModel`: the model of a release the lock pins, read through `Latti.IndexByVersion` and digested by the pin's hash rather than by reading the index (DESIGN.md §8, "what never changes is not tracked"), so a no-op run reads no index entry.
4. `Resolution`, a kept task: it needs the workspace, the lock, the registers and the pinned models, and its value is the lock's resolution when it fits, or the misfits and pin mismatches. Its function is the fit check of `planFromLock`, made pure. The value is in Lattice's own types.
5. One planning session for both stages: the workspace's and resolution's keys in planning's one key space (TASK-96). The session `readWorkspace` opens is carried on to `phaseRunSolver` instead of ending in `ProjectConfig`.
6. `phaseRunSolver`: with a lock, fetch `Resolution`; when it fits, `planFromResolution` builds the `SolverInstallPlan` for the inherited elaboration (until TASK-58); when it does not, solving is as now (TASK-138). The command writes the lock (`updateLock`), never the task.
7. Tests: the latti suite for the stage (a second session computes nothing; an edit to the lock, to a constraint or to the compiler computes the resolution again). In `latti-projects`, the oracle edits `latti.lock` and compares with the plan made from nothing.
8. READMEs (`latti`, `latti/test/projects`); `cabal build all`, `cabal test all`, `latti-projects`, `bootstrap/export-diff.sh OLD NEW`, `mise run bootstrap-check`.
<!-- SECTION:PLAN:END -->
