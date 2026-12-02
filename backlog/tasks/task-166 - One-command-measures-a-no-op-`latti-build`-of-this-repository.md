---
id: TASK-166
title: One command measures a no-op `latti build` of this repository
status: Done
assignee: []
created_date: '2026-12-01T14:34:02Z'
updated_date: '2026-12-02T06:29:51Z'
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
- [x] #1 A `mise` task measures, on this repository, a no-op `latti build latti:exe:latti` and a no-op `latti build`: wall time over several runs after a warm-up (median and spread), instructions (`perf stat -e instructions:u`), and allocation and maximum residency (`+RTS -s`)
- [x] #2 It prints the index state of `latti.lock` and the sizes of the planning database and of the traces, and fails when the build it measures runs an action
- [x] #3 Given two `latti` executables, it measures both in one run and prints them side by side
- [x] #4 Without `perf`, it says so and reports the rest
- [x] #5 `latti/README.md` names the command beside the no-op numbers it gives
- [x] #6 The no-op numbers in `latti/README.md` are retaken with it, as the baseline that TASK-58, TASK-59 and TASK-60 are measured against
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
1. bootstrap/noop-bench.sh: per executable and per build (latti:exe:latti, all), build until up to date, then time N runs with the RTS's own statistics (+RTS -t --machine-readable), count instructions with perf when it runs, and read the sizes of .latti/cache/planning and traces; fail when a measured run is not up to date. 2. A mise task noop-bench. 3. Retake the README's no-op numbers with it and name the command there.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Baseline, 2026-12-02, the latti bootstrapped from the export of this source (ghc-9.12.2, x86_64-linux), index state 2026-11-09T09:46:15Z, 10 runs each. latti build latti:exe:latti: wall 0.83 s median (0.75 to 1.00), 4.80 billion instructions, 1.40 GB allocated, 103 MB maximum residency. latti build: wall 1.48 s median (1.46 to 1.51), 9.72 billion instructions, 2.82 GB allocated, 116 MB maximum residency. Planning database 0.9 MB, traces 22.6 MB and 23.6 MB. The machine was loaded by other work (load average 9 to 14), and a second pass gave 1.14 s and 1.64 s with the same instructions (4.82 and 9.84 billion) and allocation: instructions and allocation are the numbers to compare, and the wall time is worth retaking on a quiet machine.

The times and the memory come from the runtime system (+RTS -t --machine-readable), not from the shell, so the script needs no clock and runs under an MSYS sh; the executable must be linked with -rtsopts, which latti is. Two executables are measured one after the other, since one that keeps its planning database in another form would make the other's every run a first one. mise run does not start in the agent's sandbox (read-only file system on mise.local.toml): mise tasks ls lists noop-bench, and the script it runs was run directly.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
bootstrap/noop-bench.sh, run as mise run noop-bench -- [LATTI [LATTI2]], measures a no-op latti build latti:exe:latti and a no-op latti build of this repository. Each executable first builds until it reports Up to date (at most three times), then is timed over NOOP_BENCH_RUNS runs (10 by default): wall time as median and range, allocation and maximum residency from the runtime system's statistics, instructions from perf stat -e instructions:u over three more runs, and the sizes of .latti/cache/planning and .latti/cache/traces. It prints the lock's index state, and exits 1 when a measured run is not up to date. With two executables it prints two columns. Where perf is absent or refused it says so and reports the rest. latti/README.md gives the retaken numbers beside the command's name, and CLAUDE.md lists the script.

Verified by running it: one executable (the numbers in the notes); two executables, the bootstrapped latti beside cabal's, in two columns; a perf that exits 1 on the PATH, which prints that instructions are not measured and reports the rest; and a stand-in latti that is up to date twice and then builds, which fails with exit 1 and the run's output. cabal build all and cabal test all exit 0, latti-projects passed on this source, and sh bootstrap/check.sh reports the fixpoint. mise run itself was not run in the agent's sandbox.
<!-- SECTION:FINAL_SUMMARY:END -->
