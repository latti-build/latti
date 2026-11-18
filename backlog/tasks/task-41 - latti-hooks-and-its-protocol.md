---
id: TASK-41
title: latti-hooks and its protocol
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - setup
dependencies: []
priority: low
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
For Hooks packages, `latti-hooks` and its protocol take the place of a Setup executable (`DESIGN.md` §3). It is built when a Hooks package appears in a real plan; until then a Hooks package builds through its Setup.

Two open questions settle with it: the provenance and locking of `latti-hooks` (`DESIGN.md` §16, item 3), and programs that run at analysis time (§16, item 4), which is one-way for the protocol because it is public and fixes when each hook is called.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Hooks package builds through `latti-hooks`, with no Setup executable
- [ ] #2 `DESIGN.md` §16 items 3 and 4 are closed for `latti-hooks`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
