---
id: TASK-28
title: 'Decide the declared platforms: the narrowing field and the default set'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - project
  - solver
milestone: m-3
dependencies: []
type: spike
ordinal: 108000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
With the default six platforms and no field, a project that reaches `unix` unconditionally cannot lock. To settle (`DESIGN.md` §16, item 2): the field's name and syntax; and whether the default is the six platforms, the host's platform until the field says otherwise, or the host's operating system family on both architectures. One-way for the field, which is written into project files and the lock header; two-way for the default. It settles before universal resolution lands (TASK-29).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 has the field's name and syntax and the default set, as planned; §16 item 2 is closed, with every reference to it fixed
- [ ] #2 An actionable feature task is created for `Latti.ProjectFile` reading the field and the lock's `platforms` header recording the declared platforms, and whatever depended on this spike depends on it
<!-- AC:END -->
