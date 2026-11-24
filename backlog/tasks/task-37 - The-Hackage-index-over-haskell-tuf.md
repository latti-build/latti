---
id: TASK-37
title: The Hackage index over haskell-tuf
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:27Z'
labels:
  - sources
milestone: m-4
dependencies: []
type: enhancement
ordinal: 86000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
latti's index access, beside the derived index, is the inherited `IndexUtils`, which reads through `hackage-security`. It should become its own package over `../haskell-tuf` (`tuf-core`, `tuf-repository`, `tuf-client`, `tuf-hackage`). The TUF client has never run against real Hackage, and its interoperability with python-tuf metadata is untested.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The index updates through `haskell-tuf` against the real Hackage repository
- [ ] #2 `latti/` depends on neither `hackage-security` nor the inherited `IndexUtils`
- [ ] #3 `haskell-tuf` reads metadata that python-tuf wrote
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
