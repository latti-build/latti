---
id: TASK-43
title: Design latti add and latti remove
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:01:19Z'
labels:
  - cli
dependencies: []
priority: low
type: spike
ordinal: 92000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-parsing` prints and edits the fields format exactly (`latti-parsing/EXACT.md`). What `latti add` and `latti remove` lack is the package-description layer on top, which knows each field's value syntax (`DESIGN.md` §13). Their names and flags are one-way once documented, and are reviewed against clig.dev. No milestone's scope names them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has `latti add` and `latti remove`, with the layer over `latti-parsing`'s exact tree that edits a `build-depends` value by its syntax and changes no other byte of the file
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
