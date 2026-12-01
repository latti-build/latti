---
id: TASK-12
title: A second clone of a project builds from the first clone's store
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-01T14:33:17Z'
labels:
  - engine
milestone: m-5
dependencies:
  - TASK-118
  - TASK-49
type: feature
ordinal: 61000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Every checkout builds everything itself: a cold build of this repository is 99 units and about 850 seconds (`latti/README.md`, "What has been checked"), paid again in each clone, each jj workspace and each CI job. `DESIGN.md` §9 has one global store keyed by action, so that jj workspaces of one repository share every compiled module and a CI clone hits whatever is cached.

Two things stand between a store and a second clone. An action's trace is keyed by its first output, an absolute path under the project's build directory, and its inputs are absolute paths too (`latti/README.md`, "An action's trace is keyed by its first output" and "The graph is made from paths as Cabal's code names them"), so nothing recorded in one clone matches in another. And the traces are kept in the project, in `.latti/cache/traces`, where no other project reads them. `DESIGN.md` §9 names an output by the digest of its action, and §11 shares the traces with the output store.

A store shared by projects is written by builds that run at the same time, and a lost update there is silent: a trace that one build wrote and another overwrote costs the next build a rebuild, and a trace kept without the output it names costs it a wrong answer. Today each run reads the traces whole and writes them back whole (`latti-engine/src/Latti/Engine/Trace.hs`), a read-modify-write cycle: a lock on the final write alone does not stop one build writing back what it read before another wrote, and a lock held for a whole build serialises projects that share nothing. Which database holds the traces is a question of its own (TASK-16); what this task fixes is the property, that concurrent builds lose nothing, and whatever meets it here is a cache format that can change with a version.

Outputs are still materialised in each clone's build directory. A project with no build directory of its own (`DESIGN.md` §9) is not part of this.

Depends on TASK-118: the store that holds an action's outputs and materialises them is what the second clone reads.
Depends on TASK-49: a trace stands in a clone at another path only when its keys are rooted paths and its action's digest names no checkout.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 From two clones of this repository at different paths sharing one store, `latti build` in the second, after a build in the first, runs no action
- [ ] #2 A case of `latti-projects` builds a fixture from two copies sharing one store and checks that the second build runs no action
- [ ] #3 An edit to a source file in the second clone runs the actions it reaches and no other
- [ ] #4 The store and its traces are under latti's cache root, outside both clones, and a trace is found by the digest of its action
- [ ] #5 No lost updates: two `latti build`s of different projects running at once against one store each keep every trace and output they recorded, so that a later build of either runs no action, and neither waits for the other while their actions run
- [ ] #6 Two checkouts of different revisions of one source tree build at the same time against one store: afterwards each checkout's next build runs no action, and each one's outputs are those of a clean build of its own revision
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
