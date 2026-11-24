---
id: TASK-11
title: Typed keys and tasks in the paper's form in latti-engine
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:17Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: enhancement
ordinal: 60000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` runs the prototype's action graph on a suspending scheduler (threads and STM) with constructive traces that survive the process. M0 brings it to `Build.System.cloudShake`'s shape (*Build Systems à la Carte*, `../build-systems-a-la-carte`; `DESIGN.md` §11): a `Key` GADT indexed by value type, and `Task` in the paper's form over `Monad`, here a lookup in the graph with one monadic fetch for the discovery edge. Monadic tasks are bounded per unit.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A key is a GADT indexed by the type of its value
- [ ] #2 A task is in the paper's form over `Monad`: an action is a lookup in the graph, and the discovery edge is one monadic fetch
- [ ] #3 A monadic task is bounded per unit
- [ ] #4 `latti build` runs on it, and the exports are unchanged
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
