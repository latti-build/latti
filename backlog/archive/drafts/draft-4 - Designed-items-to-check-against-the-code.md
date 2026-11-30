---
id: DRAFT-4
title: Designed items to check against the code
status: Draft
assignee: []
created_date: '2026-11-24T08:13:07Z'
updated_date: '2026-11-24T08:32:35Z'
labels: []
dependencies: []
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` states these, no task builds them, and whether `latti` does them has not been checked:

- §3: a workspace package that builds in Setup mode gets a warning naming the package and the build type.
- §10: the lock records the GHC version, and a pinned version resolves through ghcup's lookup on a fresh machine.
- §11: a warning when a discovered input under the package directory is missing from `extra-source-files`.

Each becomes a task, or a line of `latti/README.md`, once checked.
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
