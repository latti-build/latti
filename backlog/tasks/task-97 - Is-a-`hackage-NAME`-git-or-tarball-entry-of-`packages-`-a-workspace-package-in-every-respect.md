---
id: TASK-97
title: >-
  Is a `hackage:NAME`, git or tarball entry of `packages:` a workspace package
  in every respect?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:31Z'
updated_date: '2026-11-30T09:10:30Z'
labels:
  - project
dependencies: []
type: spike
ordinal: 169000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` defines a workspace package as a package listed in the project's `packages:` field (Vocabulary, §4). A workspace package has its test suites built by `latti build` and their dependencies locked (§6), is a home unit in a session (§13), gets the dev profile's options and has its warnings shown (§12), and compiles per module (§10). Whether an entry that is not a path gets all of that is not stated, and the author of a project file cannot tell what listing a package by name or by URL commits them to.

`latti` takes one answer today: a `hackage:NAME` entry is a target, built by a bare `latti build`, but it builds like a dependency and its test suites are never built (`latti/README.md`, "`hackage:NAME` packages are targets"; `Latti.LockedPlan` enables test suites and benchmarks "for the workspace packages at a path and for no others").

Waiting on the answer: git and tarball entries (TASK-39, TASK-125) behave as `hackage:NAME` entries do until this closes; which units a session makes home (§13); and which packages the dev profile's options apply to (TASK-99).

Options: a workspace package in every respect; a target only, as `latti` does; or a dependency the project pins, which is no target.

One-way: it is the meaning of a committed project file. What settles it: what cargo, uv and stack make of a member that is not a path, set against cabal's `extra-packages` and `source-repository-package`, which this field replaces. It settles before a project outside this repository commits an entry that is not a path.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md`'s Vocabulary and §4 say which entries of `packages:` are workspace packages, and §6, §10, §12 and §13 follow it
- [ ] #2 Tasks are created for what the answer makes possible
<!-- AC:END -->
