---
id: TASK-57
title: With a lock that fits, resolution is read from the lock and not computed again
status: Done
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T11:53:29Z'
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
- [x] #1 With a lock that fits, resolution is a planning task whose value is what the lock records, and a no-op run computes no task of it
- [x] #2 The lock, and the compiler, the target platform and the flag assignment, are inputs of planning
- [x] #3 The lock is written from the task's value by the command, not by the task
- [x] #4 The oracle in `latti-projects` edits `latti.lock`, and the plan brought up to date equals the plan made with no traces
- [x] #5 With no lock, or with one that does not fit, the plan and the lock written are what they were
- [x] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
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
1. Registers in a new `Latti.Resolution`: the compiler, the target platform and the installed packages, as inputs whose content is the toolchain's probe (digested from their serialised form) and passed in as `runningLatti` is. The probe and its memo stay; TASK-56 makes the probe itself an input. The flag assignment register: the project's constraints, flags and allow-newer/allow-older, from the project file (stage 1) and the command line.
2. `LockContents`: `latti.lock`'s bytes under a fixed name, as the project file is.
3. `PinnedModel`: the model of a release the lock pins, read through `Latti.IndexByVersion` and digested by the pin's hash rather than by reading the index (DESIGN.md §8, "what never changes is not tracked"), so a no-op run reads no index entry.
4. `Resolution`, a kept task: it needs the workspace, the lock, the registers and the pinned models, and its value is the lock's resolution when it fits, or the misfits and pin mismatches. Its function is the fit check of `planFromLock`, made pure. The value is in Lattice's own types.
5. One planning session for both stages: the workspace's and resolution's keys in planning's one key space (TASK-96). The session `readWorkspace` opens is carried on to `phaseRunSolver` instead of ending in `ProjectConfig`.
6. `phaseRunSolver`: with a lock, fetch `Resolution`; when it fits, `planFromResolution` builds the `SolverInstallPlan` for the inherited elaboration (until TASK-58); when it does not, solving is as now (TASK-138). The command writes the lock (`updateLock`), never the task.
7. Tests: the latti suite for the stage (a second session computes nothing; an edit to the lock, to a constraint or to the compiler computes the resolution again). In `latti-projects`, the oracle edits `latti.lock` and compares with the plan made from nothing.
8. READMEs (`latti`, `latti/test/projects`); `cabal build all`, `cabal test all`, `latti-projects`, `bootstrap/export-diff.sh OLD NEW`, `mise run bootstrap-check`.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification, against TASK-158's latti (OLD):
- cabal build all, no warnings; cabal test all: 17 suites pass, the new one `resolution` among them (a fitting lock's value; a resumed session computes nothing and reads no pinned release; the lock, a constraint, the compiler and the index stamp each compute it again; a pin the index disagrees with is the value).
- bootstrap/export-diff.sh OLD NEW: no difference in the exports of 10 projects.
- Locks written from no lock: the 7 written are byte-identical; custom-no-setup and relax write none with either, with the same output.
- With a lock, 15 invocations (build, test, run, plan, lock --locked), each run twice: the same output and exit code, but for the debug line that says which planning tasks computed, which now covers resolution. The second run computes no planning task.
- cabal run latti-projects: all 9 projects ok, with the new step that edits with-split's latti.lock to another compiler.
- sh bootstrap/check.sh: the fixpoint holds after the export is rewritten (the module lists gain Latti.Resolution and ProjectPlanning.SolverParams). mise run bootstrap-check cannot run in the sandbox (mise cannot write its state); the script it runs was run directly.

Decisions within the plan: the registers are given to the one session through a slot planning fills after probing (Latti.Planning.setRegisters), since the first stage decides them; a pinned release's digest is the lock's index state and the index files' stamp, so latti update computes the resolution again; the configuration register is digested in its Show form, the toolchain register in its Binary form. The session is kept once resolution is done, so a run that fails between the stages keeps nothing of the first stage.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
With a lock, whether it fits is a kept planning task (Latti.Resolution.Resolved) in the same session as the workspace stage: one key space for both stages (FirstStage wraps the workspace keys; the engine gains mapKeys and mapDefinition), one session opened where the workspace is read and kept once resolution is done (Latti.Planning.Planning). Its inputs are latti.lock (read through the session by the command too, so both see the same bytes), the releases the lock pins (an input per version, read through a per-version reader of the index by version, digested by index state and index stamp), and two registers: the toolchain (platform, compiler, installed packages) and the configuration (solver settings, stanzas, packages by name). Its value is the lock's resolution when it fits, or the misfits and pin mismatches; the command builds the plan from it with planFromResolution and still writes the lock itself. solverParams moved to ProjectPlanning.SolverParams so the task can use it. A no-op run computes no planning task; it still reads the pinned releases to make the plan, which is made every run until the configured graph is a task (TASK-58). Exports, locks and output are unchanged but for the debug line on planning tasks.
<!-- SECTION:FINAL_SUMMARY:END -->
