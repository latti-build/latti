---
id: DRAFT-13
title: 'The session on GHC before 9.4: the owning component alone'
status: Draft
assignee: []
created_date: '2026-11-30T09:05:19Z'
updated_date: '2026-11-30T09:13:42Z'
labels:
  - session
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
GHC before 9.4 has no multiple home units: `-unit @file`, `-working-dir` and `-this-package-name` arrive with 9.4. A session there is one component: `latti ide hie-bios` (TASK-81) answers with the flags of the component that owns the file, and `latti repl` (TASK-82) loads its first target alone (`DESIGN.md` §13).

Held because it cannot be checked: `latti` is run and tested on GHC 9.12 only (`latti/README.md`), and CI builds with the one GHC `latti.lock` and the bootstrap export are made for. It becomes a task when an older GHC is under test.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With GHC before 9.4, `latti ide hie-bios` answers with the owning component's flags alone
- [ ] #2 With GHC before 9.4, `latti repl` loads the first target alone, with its flags
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
