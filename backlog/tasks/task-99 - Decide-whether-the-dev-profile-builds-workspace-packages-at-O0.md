---
id: TASK-99
title: Decide whether the dev profile builds workspace packages at -O0
status: To Do
assignee: []
created_date: '2026-11-24T07:59:32Z'
updated_date: '2026-11-30T09:11:00Z'
labels:
  - toolchain
dependencies: []
type: spike
ordinal: 171000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Whether the dev profile builds workspace packages at `-O0` (`DESIGN.md` §12). Leaning yes. It is most visible through `latti run` (§13), and through `latti repl` and the editor, where the session's flags are the dev profile's. Build profiles, dev and release, cannot be built until it is decided: it is what the two differ in for a workspace package.

Two-way: a default. It settles when profiles are implemented.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §12 says at which optimisation level the dev profile builds workspace packages
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
