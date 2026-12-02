---
id: TASK-173
title: A component with a `.hs-boot` file compiles one module per action
status: To Do
assignee: []
created_date: '2026-12-02T04:00:41Z'
labels:
  - module-graph
dependencies:
  - TASK-15
type: feature
ordinal: 64100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A workspace component whose modules import each other in a cycle, broken by a `.hs-boot` file, keeps one `ghc --make` per pair of ways when the other components compile one module per action (TASK-15): an edit to one of its modules starts GHC over the whole component, and neither the engine nor the store sees its modules.

`DESIGN.md` §10 has a `.hs-boot` file as a node of its own: its compile writes the boot interface that the modules importing it with `{-# SOURCE #-}` read, and the module's own compile comes after them. Which modules have a boot file is known when the graph is made, since the inventory finds it beside the module's source (`Latti.Analysis.Sources`) and the component's actions already copy it beside a preprocessed module (`Latti.Analysis.Component`). No package of this repository and no `latti-projects` fixture has one.

Who benefits: whoever edits a package with a module cycle.

Depends on TASK-15: the compile node per module, the dyndep edge and the oracles, to which this adds a kind of node.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace component with a `.hs-boot` file has one compile action per module and one per `.hs-boot` file, and no `--make` node
- [ ] #2 A fixture has a cycle of two modules broken by a `.hs-boot` file: `latti build` builds it, its suite passes, and `ninja` builds its export
- [ ] #3 An edit to the `.hs-boot` file runs the compiles of the modules that import it with `{-# SOURCE #-}`, and an edit to a module of the cycle runs no compile but that module's and those of the modules that import it
- [ ] #4 After each of those edits, the engine's build and `ninja`'s each leave the outputs their own clean build of the edited sources leaves
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
