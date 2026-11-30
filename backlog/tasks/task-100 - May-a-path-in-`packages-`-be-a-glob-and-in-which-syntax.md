---
id: TASK-100
title: May a path in `packages:` be a glob, and in which syntax?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:32Z'
updated_date: '2026-11-30T09:11:26Z'
labels:
  - project
dependencies: []
priority: low
type: spike
ordinal: 172000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
cabal allows globs in the paths of `packages:` (`packages: */*.cabal`), and many multi-package projects use one; `Latti.ProjectFile` refuses an entry with a glob character, naming the entry (`DESIGN.md` §4). The owner of such a project has to list every package by hand before `latti` reads it. Neither this repository nor the project under `harness/` needs one.

Options: no globs, and the error stays; cabal's syntax, which matches `.cabal` files or directories; or a directory glob only, as cargo's `members` and uv's workspace `members` take.

The syntax is one-way once documented; the behaviour is two-way. It settles when a project wanted under `harness/` lists its packages with a glob.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 says whether a path in `packages:` may be a glob, and with which syntax
- [ ] #2 Tasks are created for what the answer makes possible
<!-- AC:END -->
