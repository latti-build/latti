---
id: TASK-28
title: The project-file field narrowing the declared platforms
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - project
  - solver
milestone: m-3
dependencies: []
ordinal: 108000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With the default six platforms and no field, a project that reaches `unix` unconditionally cannot lock. To settle (`DESIGN.md` §16, item 2): the field's name and syntax; and whether the default is the six platforms, the host's platform until the field says otherwise, or the host's operating system family on both architectures. One-way for the field, which is written into project files and the lock header; two-way for the default. It settles before universal resolution lands (TASK-29).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 has the field's name and syntax and the default set, and §16 item 2 is closed
- [ ] #2 `Latti.ProjectFile` reads the field, and the lock's `platforms` header records the declared platforms
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
