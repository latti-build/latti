---
id: TASK-24
title: 'Package sources: local paths, the Hackage index, tarball fetch and hash'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:23Z'
labels:
  - sources
milestone: m-2
dependencies: []
type: enhancement
ordinal: 73000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Package sources as Lattice's own code (`DESIGN.md` §5): local paths, the Hackage index as a source, tarball fetching and hashing, and store packages built with the same engine as workspace packages. `latti/` reads `packages:` paths and `hackage:NAME[@VERSION]` (`Latti.ProjectFile`); its index access is the derived index in `latti-hackage` and the inherited `IndexUtils`, which reads through `hackage-security`. Its package is where TASK-19 puts it.

Other sources are tasks of their own: git and tarball URLs (TASK-39), the index over TUF (TASK-37), the ordered source list (TASK-31), Stackage snapshots (TASK-40). Coarse: split it when it is picked up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A local path and a package of the Hackage index are sources behind one interface
- [ ] #2 A tarball is fetched and its hash checked
- [ ] #3 A store package is built by the same engine as a workspace package
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
