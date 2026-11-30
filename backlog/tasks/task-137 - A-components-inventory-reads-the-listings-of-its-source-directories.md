---
id: TASK-137
title: A component's inventory reads the listings of its source directories
status: To Do
assignee: []
created_date: '2026-11-30T09:05:08Z'
updated_date: '2026-11-30T09:19:14Z'
labels:
  - planning
dependencies: []
priority: medium
type: enhancement
ordinal: 122500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The inventory of a component's sources (`Latti.Analysis.Sources`) asks the file system about each candidate: for every module, each source directory and each extension in turn, and the `.hs-boot` beside what it finds. Planning `latti:exe:latti` looks 6,155 module files up, 5,394 of which find nothing. That is a system call per miss on every run, and they are reads no planning input sees: a file added where one was looked for is noticed only because the whole inventory is made again every time.

A directory's listing is an input of planning already (`Latti.Engine.Task`, `listDirectoryIfExists`; `Latti.Workspace` finds a package's `.cabal` file that way), and `DESIGN.md` §8 names the listings of a unit's source directories as what its analysis reads. An inventory made from listings reads each directory once, and a file that is looked for and not found is an input like one that is found. None of this needs the traces of planning tasks: the saving is the lookups themselves.

A listing matches a name exactly where the file system may not: `DESIGN.md` §14 has Lattice assume a case-insensitive file system when it maps module names to paths, so what a lookup finds on Windows and macOS is part of this.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The inventory of a component makes no existence check per candidate module file: for `latti plan latti:exe:latti` each source directory is listed once and no module file is looked up by name, counted (`strace -c` or the like) before and after, the numbers in the notes
- [ ] #2 A module file added in a source directory where it was looked for and not found is in the next plan's inventory
- [ ] #3 A source directory that does not exist is an empty listing, not an error
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
