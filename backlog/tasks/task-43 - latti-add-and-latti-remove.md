---
id: TASK-43
title: latti add and latti remove
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - cli
dependencies: []
priority: low
type: feature
ordinal: 92000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-parsing` prints and edits the fields format exactly (`latti-parsing/EXACT.md`). What `latti add` and `latti remove` lack is the package-description layer on top, which knows each field's value syntax (`DESIGN.md` §13; the commands are open, §16 item 12). No milestone's scope names them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A layer over `latti-parsing`'s exact tree edits a `build-depends` value by its syntax and changes no other byte of the file
- [ ] #2 `latti add PKG` and `latti remove PKG` edit a workspace package's `.cabal` file with it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
