---
id: TASK-107
title: Design building stack projects, and reading hpack
status: To Do
assignee: []
created_date: '2026-11-24T08:12:38Z'
labels:
  - project
dependencies: []
priority: low
type: spike
ordinal: 179000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Lattice builds stack projects, at a lower priority than cabal packages (`DESIGN.md` §1), and reads hpack (`package.yaml`) natively when it does, since most stack projects have no `.cabal` file checked in (§2). Neither has a design: what of `stack.yaml` is read and with what meaning, how it maps onto the project model (§4) and onto snapshots as package sources (§5; TASK-25, TASK-40), and how much of hpack is read.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §1, §2 and §4 say what Lattice reads of a stack project and of `package.yaml`, or §15 says it does not and why
<!-- AC:END -->
