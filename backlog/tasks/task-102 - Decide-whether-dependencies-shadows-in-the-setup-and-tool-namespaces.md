---
id: TASK-102
title: 'Decide whether dependencies: shadows in the setup and tool namespaces'
status: To Do
assignee: []
created_date: '2026-11-24T07:59:33Z'
labels:
  - solver
  - project
dependencies: []
type: spike
ordinal: 174000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An entry of `dependencies:` shadows a same-named package for the whole project (`DESIGN.md` §4, §5). Whether a project-level fork of `text` also replaces `text` for a Setup or a build tool. Probably yes, since the source order is the same for every solve, but it is not stated.

Two-way. It settles when the first project needs it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says whether an entry of `dependencies:` shadows in the setup and tool namespaces
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
