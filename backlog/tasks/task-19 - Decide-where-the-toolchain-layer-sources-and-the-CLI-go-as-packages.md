---
id: TASK-19
title: Decide where the toolchain layer, sources and the CLI go as packages
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - repo-ci
milestone: m-0
dependencies: []
ordinal: 105000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` is a package of its own. Where the toolchain layer (TASK-21), package sources (TASK-24) and the CLI go, as packages in this repository, is fixed at the start of M0. The solver stays in its own repository until its interface settles.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The repository layout names a package for the toolchain layer, for package sources and for the CLI, and says what each depends on
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 The layout is in `DESIGN.md`, and `CLAUDE.md`'s repository layout agrees with it
<!-- DOD:END -->
