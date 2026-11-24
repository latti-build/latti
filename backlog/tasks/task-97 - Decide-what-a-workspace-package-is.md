---
id: TASK-97
title: Decide what a workspace package is
status: To Do
assignee: []
created_date: '2026-11-24T07:59:31Z'
labels:
  - project
dependencies: []
type: spike
ordinal: 169000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Whether a `hackage:NAME`, git or tarball entry in `packages:` is a workspace package in every respect (`DESIGN.md`, Vocabulary, §4): its test suites built by `latti build` and their dependencies locked (§6), a home unit in a session (§13), `-O0` in the dev profile and its warnings shown (§12), compiled per module (§10).

One-way: the semantics of a committed project file. It settles with the project-file field set (§4).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md`'s Vocabulary and §4 say which entries of `packages:` are workspace packages, and §6, §10, §12 and §13 follow it
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
