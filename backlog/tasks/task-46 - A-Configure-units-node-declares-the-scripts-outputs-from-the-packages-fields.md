---
id: TASK-46
title: >-
  A Configure unit's node declares the script's outputs from the package's
  fields
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:04Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
ordinal: 114000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Configure unit's node takes for the script's whatever its components read under the unit's directory that no other action writes (`network`'s generated header; `Latti.Export.artifactIn`), so a path worked out wrongly there is put down to the script and not refused (`latti/README.md`, "Is it the design?").

What the analysis-time run of the script wrote cannot be the list: it is the machine's, which the committed export must not hold, and it is empty when the files are already there, which a plan made after a build must not show. So the list has to come from the package: the files its `.cabal` file names that only a script could have written, an `install-includes` or `includes` entry that is not among its sources.

`DESIGN.md` §8 (*configure*) names the `.buildinfo` as what the node writes and no other file, so the rule is a decision that this task records there. A script may also write a header the `.cabal` file names nowhere, which a C source finds through `include-dirs`; the rule has to say what that file is to the graph.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Configure unit's node declares as the script's outputs the files its `.cabal` file names that only a script could have written: an `install-includes` or `includes` entry that is not among its sources
- [ ] #2 The list is the same on every machine, and the same for a plan made before a build and one made after
- [ ] #3 A path under the unit's directory that no action writes and the package does not name is refused, not put down to the script
- [ ] #4 `network` still builds, with its generated header an output of its configure node
- [ ] #5 `DESIGN.md` §8 (*configure*) says which files beside the `.buildinfo` the node declares, and what a header the script writes that the package does not name is to the graph
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
