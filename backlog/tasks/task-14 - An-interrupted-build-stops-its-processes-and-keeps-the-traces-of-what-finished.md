---
id: TASK-14
title: An interrupted build stops its processes and keeps the traces of what finished
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:11:53Z'
labels:
  - engine
milestone: m-5
dependencies: []
type: enhancement
ordinal: 103000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Ctrl-C during a long build throws its work away. The engine publishes `Interrupted` to whoever waits on a key (`fetchKey`, `latti-engine/src/Latti/Engine/Scheduler.hs`), and a child process is cleaned up with its thread, under a job object on Windows (`withJob`, `latti/src/Latti/Process.hs`). But `build` returns the database only when it returns normally, and `latti` saves the traces after it (`latti/src/Latti/Orchestration.hs`): an interrupted build keeps no trace of the actions that finished, and the next build runs them again. On a cold build, which builds every dependency (about 850 seconds for this repository; `latti/README.md`, "What has been checked"), that is everything done so far.

Nothing has checked that an interrupt reaches the processes a child started (the linker GHC runs, the GHC a Setup runs) on either platform. `DESIGN.md` §11 ("The executor") says what a failure does and nothing of an interrupt.

Who benefits: anyone who interrupts a build, and CI jobs that are cancelled.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 After Ctrl-C during `latti build`, no process the build started is left running, on Linux and on Windows
- [ ] #2 In `latti-engine`'s suite, over a toy graph, a build interrupted while an action runs keeps the traces of the actions that had finished, and the next build does not run them
- [ ] #3 An action interrupted while it ran leaves no trace, and the next build runs it
- [ ] #4 After an interrupted `latti build`, the next `latti build` runs none of the actions that had finished
- [ ] #5 `DESIGN.md` §11, "The executor", says what an interrupt does to the running actions, to the tasks waiting on them and to the traces
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
