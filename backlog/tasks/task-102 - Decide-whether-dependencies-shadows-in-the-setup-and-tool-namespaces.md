---
id: TASK-102
title: 'Decide whether dependencies: shadows in the setup and tool namespaces'
status: Done
assignee: []
created_date: '2026-11-24T07:59:33Z'
updated_date: '2026-11-30T09:25:03Z'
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
- [x] #1 `DESIGN.md` §5 says whether an entry of `dependencies:` shadows in the setup and tool namespaces
- [x] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Decided: an entry of `dependencies:` shadows in every namespace, so a Setup or a build tool that depends on the name gets the entry too. `DESIGN.md` §5 ("Package sources") states that the source order is one for the project and not one per solve, with the alternative rejected; §4 points at it.

The field is built by TASK-26, which gains the criterion that a path entry shadows for a Setup's and a build tool's dependencies.
<!-- SECTION:FINAL_SUMMARY:END -->
