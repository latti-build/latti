---
id: TASK-102
title: 'Decide whether dependencies: shadows in the setup and tool namespaces'
status: To Do
assignee: []
created_date: '2026-11-24T07:59:33Z'
updated_date: '2026-11-30T09:12:41Z'
labels:
  - solver
  - project
dependencies: []
type: spike
ordinal: 174000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An entry of `dependencies:` shadows a same-named package for the whole project (`DESIGN.md` §4, §5). Whether a project-level fork of `text` also replaces `text` for a Setup or a build tool. Probably yes, since the source order is the same for every solve, but it is not stated. `Latti.Solve` already lets a workspace package at a path shadow the index in the one map of releases its solves read.

`dependencies:` in the project file (TASK-26) is where the shadowing is built. That task is not held up by this question, so what it does in the setup and tool namespaces becomes the answer unless this is decided first.

Two-way. It settles when `dependencies:` is read (TASK-26), or sooner.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says whether an entry of `dependencies:` shadows in the setup and tool namespaces
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
