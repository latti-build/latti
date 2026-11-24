---
id: TASK-56
title: The lock and the toolchain as planning inputs
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:40Z'
labels:
  - planning
  - toolchain
dependencies:
  - TASK-54
  - TASK-55
priority: high
type: enhancement
ordinal: 124000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The lock is read as an input. The toolchain's probe is an input digested by the installation's fingerprint, in place of `Latti.Toolchain`'s memo and its file.

Why: a no-op `latti build` once probed the toolchain again, rewriting `.latti/cache/toolchain` and opening about 5,400 files instead of about 290, because the memo is probed again when any directory on `PATH` changes, and which stamp changed is not known; a trace names the input that changed.

The registers are inputs too: the compiler the command line or the project file names, the target platform, the flags, the profile.

A stage is not wrapped in a task while its code still reads the file system by itself: it lands as the inherited code of the stage is replaced by Lattice's own, written as tasks.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The lock is read as an input of planning
- [ ] #2 The toolchain's probe is an input digested by the installation's fingerprint; `Latti.Toolchain`'s memo and `.latti/cache/toolchain` are gone
- [ ] #3 A change to a directory on `PATH` that leaves the installation as it was does not probe the toolchain again
- [ ] #4 The registers are inputs: the compiler the command line or the project file names, the target platform, the flags, the profile
- [ ] #5 The oracle (TASK-55) edits the lock and changes the compiler
- [ ] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #7 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
