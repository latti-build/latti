---
id: TASK-33
title: latti why
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - cli
  - solver
milestone: m-3
dependencies: []
type: feature
ordinal: 109000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
PubGrub's incompatibility explanations become the text of resolution errors, and of `latti why`, which is open (`DESIGN.md` §5, §11, §13). Resolution errors and `latti why` are per namespace. Its name and flags are reviewed against clig.dev when it is implemented (`DESIGN.md` §16, item 12).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti why PKG` says why a package is in the plan, per namespace
- [ ] #2 `DESIGN.md` §13 marks it implemented
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
