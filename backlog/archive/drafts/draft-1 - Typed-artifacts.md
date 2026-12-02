---
id: DRAFT-1
title: Typed artifacts
status: Draft
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:03Z'
labels:
  - graph-constructor
dependencies: []
priority: low
type: enhancement
ordinal: 120000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An artifact of the graph constructor is untyped: an interface, an object and a package db are the same type, and a consumer can be handed the wrong kind. Typed artifacts (interface, object, db) are worth their cost only if the untyped ones let a wrong kind through: record the case that did before starting.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The notes name a case where an untyped artifact let a wrong kind through
- [ ] #2 An artifact's kind (interface, object, package db) is in its type, and handing one where another is wanted does not compile
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
