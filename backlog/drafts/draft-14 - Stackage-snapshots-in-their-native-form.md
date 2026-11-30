---
id: DRAFT-14
title: Stackage snapshots in their native form
status: Draft
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:48Z'
labels:
  - sources
dependencies: []
priority: low
type: feature
ordinal: 89000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Stack's users, and anyone who wants a set of versions known to build together, name a Stackage snapshot. `DESIGN.md` §1 has Lattice fetch snapshots from Stackage, and §5 has a snapshot as a source of packages, not of constraints, in the ordered list of package sources: below the project's own entries, which shadow it, and above the Hackage index, which it shadows. Read in Stackage's own format it also carries flags, hidden packages and Hackage revision pins, which a `cabal.config` list of constraints loses. The header of `latti.lock` records the snapshot with its hash (§5).

It is coarse, and more than one task: the format, the fetch, the flags and revision pins, the lock's header.

It waits for the project-file field that names a snapshot, which is undecided (TASK-25). `DESIGN.md` §15 lists snapshots as deferred.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project names a Stackage snapshot, read in Stackage's own format, and resolves to its versions
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
