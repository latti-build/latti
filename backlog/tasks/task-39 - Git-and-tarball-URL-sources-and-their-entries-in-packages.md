---
id: TASK-39
title: 'Git and tarball URL sources, and their entries in packages:'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:28Z'
labels:
  - sources
  - project
dependencies: []
type: feature
ordinal: 88000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`packages:` takes paths and `hackage:NAME[@VERSION]`. Git repositories and tarball URLs are sources too (`DESIGN.md` §5), with entry schemes of their own in `packages:` (`DESIGN.md` §4), fetched by the package sources (TASK-24). No milestone's scope names them.

Undecided beside it (TASK-97): whether such an entry is a workspace package in every respect.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A git repository at a commit, and a tarball URL, are package sources, fetched and hashed
- [ ] #2 `packages:` takes an entry scheme for each, and the lock records what was fetched
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
