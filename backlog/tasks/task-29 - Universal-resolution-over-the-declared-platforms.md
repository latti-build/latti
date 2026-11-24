---
id: TASK-29
title: Universal resolution over the declared platforms
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:24Z'
labels:
  - solver
milestone: m-3
dependencies:
  - TASK-28
type: feature
ordinal: 78000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` resolves with `pubgrub` and `pubgrub-cabal` for the host platform: flags as decision variables, `build-tool-depends` and `setup-depends` as solves of their own, the lock as the plan's committed subset, read and written, and `--locked`. Built of universal resolution: the reduction for one platform, the one latti runs on, and the lock's `platforms` header (`DESIGN.md` §5; `latti/README.md`).

Missing: one resolution for every declared platform (TASK-28), and with it the union over platform conditionals, buildability on each platform as a constraint, and the error naming the conditional.

The committed Windows export waits for a lock that covers Windows (TASK-69): on Windows the plan adds `temporary` and `zlib-clib`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 One resolution covers every declared platform, with the union over platform conditionals
- [ ] #2 Buildability on each declared platform is a constraint, and its failure is an error naming the conditional
- [ ] #3 The one `latti.lock` builds this repository with `--locked` on Linux and on Windows
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
