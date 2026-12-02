---
id: DRAFT-22
title: A foreign export's stub header is a declared output of its module's compile
status: Draft
assignee: []
created_date: '2026-12-02T04:00:42Z'
labels:
  - module-graph
  - graph-constructor
dependencies: []
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A module with a `foreign export` has GHC write a stub header beside its object, and a C source of the component may include it. No action declares the header (`Latti.Action`: the stub headers a compile may also write are not listed). So it reaches the C source's compile as a discovered file that no action produces, which the executor takes for a source and a checked discovery file would refuse (TASK-47), and a store that restores an action's declared outputs does not bring it back (TASK-118). `DESIGN.md` §10 has the stub header as an output of its module's compile.

Held because how the graph knows which modules write one is not designed. It is not in the `.cabal` file, an output declared for every module would be missing for most of them, and `DESIGN.md` §8 lets a dynamic output add edges and never outputs. It becomes a task when that is, after a workspace component compiles one module per action (TASK-15), where the header is there before a C source that includes it is compiled, undeclared as today.
<!-- SECTION:DESCRIPTION:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
