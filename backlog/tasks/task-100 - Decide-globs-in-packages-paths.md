---
id: TASK-100
title: 'Decide globs in packages: paths'
status: To Do
assignee: []
created_date: '2026-11-24T07:59:32Z'
labels:
  - project
dependencies: []
type: spike
ordinal: 172000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
cabal allows globs in the paths of `packages:`; `Latti.ProjectFile` refuses them, naming the entry (`DESIGN.md` §4). Whether Lattice reads them, and with which syntax.

The syntax is one-way once documented; the behaviour is two-way.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 says whether a path in `packages:` may be a glob, and with which syntax
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
