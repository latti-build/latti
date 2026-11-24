---
id: TASK-5
title: The rest of a test run as edges
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:17Z'
labels:
  - engine
dependencies: []
type: feature
ordinal: 30000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti build` runs the exported action graph through `latti-engine` (`DESIGN.md` §8, §11), in place of cabal-install's builder and file monitors. Two things cabal-install's test phase wrote are not edges of that graph: the package log of a test run, and the `hpc markup` report (`DESIGN.md` §8: the output captured into a log, and with coverage, `hpc sum` and `hpc markup`). It adds edges and changes no shape that other work holds.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A test run's output is captured into the package log, by an edge of the graph
- [ ] #2 With coverage on, the `hpc markup` report is written by an edge of the graph
- [ ] #3 Both are in the JSON and Ninja exports, and the committed exports are rewritten in the same commit
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
