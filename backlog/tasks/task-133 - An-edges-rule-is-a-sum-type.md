---
id: TASK-133
title: An edge's rule is a sum type
status: To Do
assignee: []
created_date: '2026-11-30T09:05:06Z'
updated_date: '2026-11-30T09:14:32Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 156500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An edge's rule is a `String` (`edgeRule` in `Latti.Export`: `ghc`, `setup`, `configure`, `test`, `ghc-pkg` and eleven more), and code reads it as text to decide what to do. `Latti.Build` tells a failed configure from a failed registration from a failed test by the rule's name and by how the edge's description starts (`setup configure`, `setup register`, `setup test`), which decides the failure a user is shown; `Latti.Export` marks the edges that read the source tree by `elem ["setup", "ghc"]`; and an edge's log file is named from it. A description reworded, or a rule misspelt where an edge is made, changes what the build reports, and nothing fails.

A closed set is a sum type (`DESIGN.md` §14, *Paths, text and order*).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `edgeRule` is a sum type, with a constructor for each rule the exports name; which phase a Setup edge runs is data of the edge
- [ ] #2 `Latti.Build` names the phase a failed edge belongs to by its rule, and no code reads an edge's description to decide anything
- [ ] #3 The rule names of the Ninja and JSON exports are rendered from the type in one place
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
