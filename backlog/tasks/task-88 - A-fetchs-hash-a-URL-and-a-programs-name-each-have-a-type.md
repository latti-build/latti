---
id: TASK-88
title: A fetch's hash, a URL and a program's name each have a type
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T04:02:16Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 156000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What means something to Lattice has a type of its own, never bare text (`DESIGN.md` §14, *Paths, text and order*). Held as `String`s today: a fetch's hash (`fetchSha256` in `Latti.Export`), for which `Latti.Lock` already has `Sha256`; a URL, a fetch's (`fetchUrl`) and a git or tarball source's in `Latti.Lock`; and a program's name, the key of `unitProgramPaths` (`Latti.ConcretePlan`), `settingsProgramPaths` (`Latti.Toolchain`) and `graphPrograms` (`Latti.Export`). A git commit has its type (`Latti.Lock.GitCommit`), which is the model.

Nothing stops a hash from being passed where a URL is wanted, or a program being looked up by a name that no program has. An edge's rule, the other bare `String` with a meaning, is TASK-133.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A fetch's hash is `Latti.Lock`'s `Sha256`
- [ ] #2 A URL has a type, in a fetch and in the lock's sources
- [ ] #3 A program's name has a type, the key of `unitProgramPaths`, `settingsProgramPaths` and `graphPrograms`
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
