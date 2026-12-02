---
id: TASK-60
title: A no-op build plans nothing
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T05:46:48Z'
labels:
  - planning
  - engine
milestone: m-7
dependencies:
  - TASK-59
  - TASK-166
priority: medium
type: enhancement
ordinal: 128000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With every stage a planning task, a no-op run still has to hand the engine its action graph, and the graph is the larger part of a no-op `latti build` (`latti/README.md`, "Planning runs whole on every invocation": three-fifths of the allocation making it, a quarter the dry run, the engine's graph and its traces). `DESIGN.md` §8 has the last stage's value be the graph as the engine holds it, so that a no-op run checks planning's inputs, reads that one value and runs the engine's own check; its target for this repository is a few hundred milliseconds. This task takes planning out of a no-op run; what is left after it is the engine's own check of the graph and the reading of the traces, a quarter of the allocation today, which TASK-70 and TASK-73 are about, so the target is met by those together with this.

The form matters. A graph kept with `String` paths is not it: decoding one costs a fifth to a third of planning it. The kept graph is in the engine's `Path` form with the command digests, so that reading it converts nothing and digests nothing; on a no-op run that also takes away the rendering of each command to digest it and the conversion of the analysis's graph for the engine.

The kept graph's keys follow the engine's `Path` as it is. If the engine's keys become rooted (TASK-49), the kept form is rewritten with them: the kept graph is a cache whose format can change, so that is a preference of order and not a prerequisite.

The measurement is taken with the command TASK-166 adds, where it exists.

Depends on TASK-59: the kept graph stands while the inputs the analyses name stand.
Depends on TASK-166: the measurement before and after is taken with the command it adds, and the baseline it records.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A no-op `latti build` computes no planning task: it checks planning's inputs, reads the build graph and runs the engine's check
- [ ] #2 The build graph is kept as the engine holds it, in `Path` form with its command digests, and reading it decodes no `String` path and digests no command
- [ ] #3 A no-op `latti build` of this repository is measured before and after with the command TASK-166 adds: the time, the instructions and the allocation are in the notes, with how much of what is left is the engine's check and the reading of the traces
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
