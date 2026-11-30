---
id: TASK-99
title: Decide whether the dev profile builds workspace packages at -O0
status: Done
assignee: []
created_date: '2026-11-24T07:59:32Z'
updated_date: '2026-11-30T09:25:03Z'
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
- [x] #1 `DESIGN.md` §12 says at which optimisation level the dev profile builds workspace packages
- [x] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Decided: the dev profile builds workspace packages at `-O0`, the release profile at `-O1`, and both build dependencies at `-O1`. `DESIGN.md` §12 states it with its two reasons (compile time, and an interface without unfoldings, so that an edit to a function's body stops at its module by early cutoff) and the alternative rejected; the lines in §12 and §13 that named this spike are gone.

What the answer changes is build profiles, which are held as a draft: it waited on this spike and on how a profile is chosen (TASK-127), and now waits on TASK-127 alone. TASK-97 and TASK-127 cite §12 in place of this spike. No task was created, since no part of profiles can be built before TASK-127 closes. `latti/README.md` says that `latti` has no profiles and builds everything at `-O1`.
<!-- SECTION:FINAL_SUMMARY:END -->
