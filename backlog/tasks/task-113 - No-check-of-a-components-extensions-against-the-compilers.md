---
id: TASK-113
title: No check of a component's extensions against the compiler's
status: To Do
assignee: []
created_date: '2026-11-24T08:32:35Z'
labels:
  - planning
dependencies: []
type: enhancement
ordinal: 185000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §2 has no table of known extensions: a language and an extension are names that Lattice turns into `-X` flags, and a name GHC does not know is GHC's error. `latti` inherits a check in `Latti.Provider` that the compiler supports a component's extensions. It sees `default-extensions` and not `other-extensions`, which the package model leaves out (20,622 revisions in the index name some), so a component listing one GHC lacks is planned and fails where a module uses it (`latti/README.md`, "Is it the design?").
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Planning makes no check of a component's extensions against the compiler's, and a component naming an extension GHC lacks fails in GHC, with GHC's error
- [ ] #2 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
