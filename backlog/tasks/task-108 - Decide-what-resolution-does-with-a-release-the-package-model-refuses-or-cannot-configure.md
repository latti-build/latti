---
id: TASK-108
title: >-
  Decide what resolution does with a release the package model refuses or cannot
  configure
status: To Do
assignee: []
created_date: '2026-11-24T08:12:38Z'
labels:
  - solver
dependencies: []
type: spike
ordinal: 180000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §2 refuses some revisions of the index (26 of the 57 files `Cabal-syntax` patches before reading, the 3 with a path outside the package, and any of a newer `cabal-version` than the parser reads) and refuses a component whose `main-is` is outside the package where it is configured (5 revisions, `hledger` 0.24 to 0.25.1). §5 does not say whether resolution avoids such a release.

`latti` reads a refused revision as a release with no component (`Latti.Package.Read.placeholder`), which a solve cannot use; where the derived index holds a stored form of the same revision the solver reads that instead, so the solver and the planner can disagree until the index stores the model (TASK-104). A release whose component cannot be configured is resolved like any other, and a plan that holds one fails to plan, naming the package (`latti/README.md`, "Is it the design?").

Two-way: it changes which release a solve picks, and the lock records what was chosen.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says what resolution does with a release the model refuses, and with one whose component cannot be configured
<!-- AC:END -->
