---
id: TASK-13
title: A digest per path kind, an interface by its ABI hash
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:19Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: enhancement
ordinal: 62000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Every output hashes by content. `DESIGN.md` §11 (partial) has a digest per path kind: an interface hashes by GHC's own ABI hash stored in the `.hi` file, so that early cutoff agrees with GHC's recompilation logic, and an object by content. M0 must answer whether the ABI hash in a `.hi` file gives early cutoff in practice.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An interface's digest is its ABI hash; an object's is its content
- [ ] #2 On the per-module build, changing a comment in a module runs nothing downstream
- [ ] #3 Changing a type runs exactly the importers
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
