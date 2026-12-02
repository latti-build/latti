---
id: DRAFT-2
title: 'Cross-compilation: the execution platform and the target platform'
status: Draft
assignee: []
created_date: '2026-11-24T08:13:07Z'
labels: []
dependencies: []
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §8 has Buck2's split between the execution platform and the target platform: the dependency plugin, the persistent worker, Setup executables and `alex` run on the execution platform, and libraries build for the target platform. §15 defers cross-compilation and non-native backends, and the toolchain description (§10; TASK-21) is what keeps them possible. Nothing in `latti` builds for a platform other than the host's. Not a task until cross-compilation is taken up.
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
