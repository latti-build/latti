---
id: TASK-4
title: The Windows export
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - windows
  - repo-ci
dependencies: []
type: task
ordinal: 25000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti plan` exports the plan's action graph as JSON and as Ninja (`DESIGN.md` §8, §13), and latti bootstraps from the committed export on Linux; the `bootstrap` job checks on every pull request and push to main that the bootstrapped latti writes the export back unchanged. latti's own export builds on Windows with `ninja`, from a lock solved there (`DESIGN.md` §13, "The Windows rendering"), checked by hand. CI builds and runs `cabal test all` on Windows, but neither the bootstrap nor `latti-projects` runs there.

What is left needs a Windows machine with GHC, `ninja` and an MSYS `sh`. It holds nothing up and goes on beside the rest. It comes first among the work beside the rest because what it finds costs more the later it is found (`DESIGN.md` §16, item 13). Its last part (TASK-4.4) waits for universal resolution.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The `bootstrap` workflow's fixpoint check passes on Windows (`DESIGN.md` §14)
- [ ] #2 `DESIGN.md` §16 item 13 is closed
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
