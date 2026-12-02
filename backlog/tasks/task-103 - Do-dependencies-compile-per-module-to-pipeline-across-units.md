---
id: TASK-103
title: Do dependencies compile per module, to pipeline across units?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:33Z'
updated_date: '2026-12-02T04:02:14Z'
labels:
  - module-graph
  - worker
dependencies:
  - TASK-15
  - TASK-35
priority: low
type: spike
ordinal: 175000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A workspace package's module starts once the interfaces it imports are written; a dependency's `--make` node reads the units of its closure whole (`DESIGN.md` §8, "What a dependent reads of a unit"), so on a cold build a dependency waits for each of its dependencies to be compiled and linked. With a persistent worker to remove the cost of a process per module (`DESIGN.md` §10), a dependency could compile per module too, with the machinery workspace packages have. The gain is the cold build's critical path, not early cutoff. A module that uses Template Haskell waits for the whole upstream library all the same, which its splices load.

Options: `--make` per dependency, as §10 has it, or per module. The alternatives §10 rejects are there.

What is blocked: nothing that is designed. §10 builds a dependency with `--make` until this is answered, and the answer changes only the granularity of a dependency's entries in the store. It cannot be answered without measuring the cold-build critical path of a deep chain both ways.

Two-way: only the granularity of a dependency's store entries changes, not the lock, the project file or the CLI.

The measurement also needs the worker pool, which is not a task yet: without it the per-module side pays a GHC start per module, and the comparison says nothing about the design it is meant to decide.

Depends on TASK-15: the per-module machinery that the measurement runs a dependency through.
Depends on TASK-35: the worker that the per-module side is measured through is designed by that spike, and built by the tasks it creates.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The cold-build critical path of a deep chain (`text`, `parsec`, `Cabal-syntax`, `Cabal`) is measured with `--make` per dependency and with a compile per module through the worker, and the numbers are in the notes
- [ ] #2 `DESIGN.md` §10 says how a dependency is compiled, with the measurement as the reason, in place of the line that leaves it undecided
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
