---
id: TASK-42
title: latti tree, and output rendering
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - cli
dependencies: []
ordinal: 111000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` has `build`, `test`, `run`, `plan` with `--format json` and `--format ninja`, and `--message-format json` (`DESIGN.md` §13). Left of the CLI, besides `latti why` (TASK-33): `latti tree`, the target-level query that runs no compiler (`DESIGN.md` §11, open), and output rendering. The CLI grows with each milestone rather than as a milestone of its own. Coarse: split it when it is picked up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti tree` prints the target graph, with no compiler run
- [ ] #2 Output is rendered as `DESIGN.md` §13 says
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
