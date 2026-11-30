---
id: DRAFT-9
title: >-
  The index is read and verified without `hackage-security` or the inherited
  `IndexUtils`
status: Draft
assignee: []
created_date: '2026-11-30T09:05:18Z'
updated_date: '2026-11-30T09:12:58Z'
labels:
  - sources
dependencies: []
type: enhancement
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti`'s access to the Hackage index, beside the derived index of `latti-hackage`, is inherited from cabal-install: `Distribution.Client.IndexUtils` (1,093 lines), which reads the index through the `hackage-security` library, with `Latti.Update` calling `Hackage.Security.Client` for `latti update`. Lattice's own code for it is one more plank of the inherited code replaced (`latti/README.md`, "Is it the design?"). What `latti` does stays the same, so the exports must not move.

It waits for the answer to which TUF client the new code is written over: whether `../haskell-tuf` can verify the index hackage.haskell.org serves (TASK-37). If the answer keeps `hackage-security` as the verifier, the first criterion narrows to the inherited `IndexUtils`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti/` depends on neither `hackage-security` nor the inherited `Distribution.Client.IndexUtils`
- [ ] #2 `latti update` brings the index up to date from hackage.haskell.org, verified as `DESIGN.md` §5 says
- [ ] #3 The exports do not move: `bootstrap/export-diff.sh` finds the old and the new `latti` writing the same plans
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
