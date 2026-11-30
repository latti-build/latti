---
id: TASK-19
title: Decide where the toolchain layer, sources and the CLI go as packages
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:29Z'
labels:
  - repo-ci
milestone: m-5
dependencies: []
type: spike
ordinal: 105000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` is a package of its own. Where the toolchain layer (TASK-21), package sources (TASK-24) and the CLI go, as packages in this repository, is fixed at the start of M0. The solver stays in its own repository until its interface settles.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` names a package for the toolchain layer, for package sources and for the CLI, and says what each depends on; `CLAUDE.md`'s repository layout agrees with it
- [ ] #2 The toolchain layer (TASK-21) and package sources (TASK-24) are rewritten to the layout, and actionable tasks are created for what it adds
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Not done. Archived: decided. New pieces go into `latti/` as `Latti.*` modules, not into new packages, unless a piece has a reason of its own to stand apart, as `latti-parsing` and `latti-engine` do (`latti/README.md`, "Is it the design?"; `CLAUDE.md`, "Where the project is").
<!-- SECTION:NOTES:END -->
