---
id: DRAFT-21
title: A test suite's code generators run as an action
status: Draft
assignee: []
created_date: '2026-11-30T14:19:10Z'
updated_date: '2026-11-30T14:19:15Z'
labels:
  - graph-constructor
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A test suite may name `code-generators`: executables that run after its preprocessors, write modules into a target directory and print their names (Cabal's `Build.generateCode`). `latti` does not run them and its package model does not hold the field, so such a suite is planned without the modules they would write and fails to compile (`latti/README.md`, "Is it the design?"). Two revisions in the index of 2026-11-09 have the field. Who benefits: a project whose test suite has generators, which `latti` cannot build today.

`DESIGN.md` §8 ("No program runs before the graph exists") has the design: the generators run in an action of the suite's unit, the names they print are a response file of the suite's `ghc --make`, and the suite compiles as a dependency's component does, one node per way, on a workspace package too (§10). No program runs while the graph is made.

Waits for TASK-157: a generator writes a directory whose files are known only once it ran, and whether its action may declare such a directory, or the generators run in the node that compiles and links the suite, is undecided. The action cannot be written until it is.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A fixture test suite with `code-generators` builds, and `latti test` runs it with the generated modules in it
- [ ] #2 The package model holds `code-generators`, and `model-differential` is at zero on the index and on the cabal repository
- [ ] #3 The plan of the suite has the generators in an action of its unit and one compile node per way, with no node per generated module
- [ ] #4 `ninja` builds the fixture from its export with latti absent
- [ ] #5 `latti/README.md` no longer lists `code-generators` among the fields the model does not hold
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
