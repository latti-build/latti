---
id: TASK-103
title: Decide whether dependencies compile per module, for pipelining across units
status: To Do
assignee: []
created_date: '2026-11-24T07:59:33Z'
labels:
  - module-graph
  - worker
dependencies: []
type: spike
ordinal: 175000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A workspace package's module starts once the interfaces it imports are written; a dependency's `--make` node reads the units of its closure whole (`DESIGN.md` §8, "What a dependent reads of a unit"), so on a cold build a dependency waits for each of its dependencies to be compiled and linked. Once the worker (TASK-35, M4) has removed the per-module process cost, a dependency could compile per module too, with the machinery workspace packages have; the gain is the cold build's critical path, not early cutoff. A module that uses Template Haskell waits for the whole upstream library all the same, which its splices load.

Options: `--make` per dependency, as §10 has it, or per module. The alternatives §10 rejects are there.

Two-way: only the granularity of a dependency's store entries changes, not the lock, the project file or the CLI. It settles after M4, by measuring the cold-build critical path of a deep chain (`text`, `parsec`, `Cabal-syntax`, `Cabal`) with `--make` per dependency against per module.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The cold-build critical path of a deep chain is measured with `--make` per dependency and per module, and the numbers are in the notes
- [ ] #2 `DESIGN.md` §10 says how a dependency is compiled, with the measurement as the reason
- [ ] #3 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
