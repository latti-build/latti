---
id: DRAFT-5
title: '`latti test` with coverage writes the hpc report'
status: Draft
assignee: []
created_date: '2026-11-30T09:05:18Z'
updated_date: '2026-12-02T04:48:57Z'
labels:
  - engine
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With coverage on, a test run ends with `hpc sum` and `hpc markup` (`DESIGN.md` §8, the *test* entry of "The action vocabulary"), and neither is an edge of the graph: the unit record keeps the path of the `.tix` file a run writes, and nothing writes a report (`latti/README.md`, "What has been checked": coverage has never been run).

Held because nothing turns coverage on. No flag, no field of the project file and no profile attribute sets it (`packageConfigCoverage`, `latti/src/Distribution/Client/ProjectConfig/Types.hs`, has no setter), and `DESIGN.md` does not say how a user asks for it. Whether coverage is an attribute of a profile, and how it is set, is part of how a profile's attributes are chosen (TASK-127); it becomes a task once that is answered. The log of a test run is TASK-5.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With coverage on, `latti test` writes the `hpc markup` report and prints the `hpc sum` totals, by edges that the JSON and Ninja exports contain
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
