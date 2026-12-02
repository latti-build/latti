---
id: TASK-156
title: '`latti` refuses to plan on a platform the project does not declare'
status: To Do
assignee: []
created_date: '2026-11-30T14:12:01Z'
updated_date: '2026-12-02T03:59:13Z'
labels:
  - project
  - solver
milestone: m-10
dependencies:
  - TASK-155
type: feature
ordinal: 77800
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The declared platforms are the platforms a project is locked for (`DESIGN.md` §5), and `latti` plans only for one of them: on any other, every planning command fails before it solves, with or without a lock, and no flag overrides it. Today the platform `latti` runs on is checked against the header of the lock only (`Latti.LockedPlan`: "latti.lock covers …, not …"), and that mismatch is solved around. So on a platform its author never declared, a project is resolved for that platform and its lock is rewritten, and what the project does not build on is found later, in a compiler's error on `unix`.

Who benefits: someone who checks out a project for Linux and macOS on Windows is told at once that the project does not declare the platform, and that the project file is where a platform is added, in place of a rewritten lock and a failed compile.

Depends on TASK-155: a project declares platforms other than the default six only through `platforms:`, and no machine this repository is checked on is outside the six, so the refusal cannot be shown without the field.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In a project whose `platforms:` does not hold the platform `latti` runs on, `latti lock`, `latti plan`, `latti build`, `latti test` and `latti run` fail before solving, with a lock and without one, with a non-zero exit status
- [ ] #2 The error names the platform `latti` runs on, the declared platforms and the `platforms:` field of the project file
- [ ] #3 The refused command neither writes nor changes `latti.lock`, and no flag makes it plan
- [ ] #4 A fixture pins the message
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
