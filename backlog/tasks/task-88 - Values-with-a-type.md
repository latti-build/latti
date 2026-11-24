---
id: TASK-88
title: Values with a type
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:58Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 156000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A value with a meaning has a type of its own (`DESIGN.md` §14). Held as text today: a fetch's hash, which should be `Latti.Lock`'s `Sha256` (`fetchSha256`); a git commit and a URL; a program's name (`unitProgramPaths`, `keyProgramPaths`, `graphPrograms`); and an edge's rule, where `Latti.Build` tells a failed configure from a failed test by the rule's name and the start of its description.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A fetch's hash is a `Sha256`; a git commit, a URL and a program's name each have a type
- [ ] #2 An edge's rule is a sum type, and `Latti.Build` tells a failed configure from a failed test by it
- [ ] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
