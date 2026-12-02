---
id: DRAFT-3
title: Cross-process or cross-machine task execution
status: Draft
assignee: []
created_date: '2026-11-24T08:13:07Z'
labels: []
dependencies: []
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §11 names it as not designed: an orchestrator and a builder protocol, which constructive traces make an addition rather than a redesign. §15 defers remote cache and remote execution. It waits on the store (TASK-12) and on what crosses store roots (TASK-9).
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
