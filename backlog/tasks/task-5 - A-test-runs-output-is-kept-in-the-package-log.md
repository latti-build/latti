---
id: TASK-5
title: A test run's output is kept in the package log
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:11:00Z'
labels:
  - engine
dependencies: []
type: feature
ordinal: 30000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti test` runs each suite in the console and keeps nothing: once the terminal has scrolled, or in CI, the output of a failing suite is gone. `DESIGN.md` §8 has a test run's output captured into a log (the *test* entry of "The action vocabulary"), and the unit record already carries where the log goes and what it is called (`testRunLogDir` and `testRunLogTemplate`, `latti/src/Latti/Analysis.hs`), but no edge of the graph writes it: `latti build` runs the export's `test` edge, and the package log is not an edge (`latti/README.md`, the `Latti.Build` row and "The build path, enumerated").

The log is written by an edge so that a build by `ninja test` on the export keeps it too: the engine and `ninja` run one graph.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 After `latti test`, the output of each suite is in a log file under its unit's test directory, named by the unit's log template, and it is still shown in the console
- [ ] #2 The output of a failing suite is in its log too
- [ ] #3 The log is written by an edge of the graph, which the JSON and Ninja exports contain, and `ninja test` on the export writes the same file
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
