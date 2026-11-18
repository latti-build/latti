---
id: TASK-41
title: Design latti-hooks and its protocol
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - setup
dependencies: []
priority: low
type: spike
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
For Hooks packages, `latti-hooks` and its protocol take the place of a Setup executable (`DESIGN.md` §3). It is built when a Hooks package appears in a real plan; until then a Hooks package builds through its Setup.

Two open questions settle with it: the provenance and locking of `latti-hooks` (`DESIGN.md` §16, item 3), and programs that run at analysis time (§16, item 4), which is one-way for the protocol because it is public and fixes when each hook is called.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §3 has `latti-hooks` and its protocol as planned: a Hooks package builds through it, with no Setup executable
- [ ] #2 `DESIGN.md` §16 items 3 and 4 are closed for `latti-hooks`, with every reference to them fixed
- [ ] #3 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
