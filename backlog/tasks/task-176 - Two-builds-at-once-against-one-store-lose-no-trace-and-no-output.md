---
id: TASK-176
title: Two builds at once against one store lose no trace and no output
status: To Do
assignee: []
created_date: '2026-12-02T04:01:28Z'
updated_date: '2026-12-02T05:46:46Z'
labels:
  - engine
milestone: m-9
dependencies:
  - TASK-12
type: feature
ordinal: 61100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A store shared by projects (TASK-12) is written by builds that run at the same time: two jj workspaces of one repository, two projects, two CI jobs on one runner. A lost update there is silent: a trace that one build wrote and another overwrote costs the next build a rebuild, and a trace kept without the output it names costs it a wrong answer.

Today each run reads the traces whole and writes them back whole (`latti-engine/src/Latti/Engine/Trace.hs`), a read-modify-write cycle: a lock on the final write alone does not stop one build writing back what it read before another wrote, and a lock held for a whole build serialises projects that share nothing. Which database holds the traces is a question of its own (TASK-16); what this task fixes is the property, that concurrent builds lose nothing, and whatever meets it here is a cache format that can change with a version.

Two builds may also run the same action at once. Running it twice is harmless and is not to be prevented: nothing here depends on one process waiting for another. What must hold is that an output is stored whole or not at all, that a trace is recorded only after the outputs it names are stored, and that a build stopped between the two leaves a store the next build is correct from.

Depends on TASK-12: the store and the traces under latti's cache root, which more than one build writes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 No lost updates: two `latti build`s of different projects running at once against one store each keep every trace and output they recorded, so that a later build of either runs no action, and neither waits for the other while their actions run
- [ ] #2 Two checkouts of different revisions of one source tree build at the same time against one store: afterwards each checkout's next build runs no action, and each one's outputs are those of a clean build of its own revision
- [ ] #3 In `latti-engine`'s suite, two builds over toy graphs that share a store and run at the same time each keep every trace they recorded
- [ ] #4 Two builds that run the same action at once each finish with its outputs whole: neither reads a partly written output, and neither waits for the other
- [ ] #5 A build killed between storing an action's outputs and recording its trace leaves a store from which the next build is correct, and a test in `latti-engine`'s suite stops a build at that point
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
