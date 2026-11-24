---
id: TASK-15
title: A compile action per module from the plugin's JSON
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:19Z'
labels:
  - module-graph
  - toolchain
milestone: m-0
dependencies:
  - TASK-62
type: feature
ordinal: 64000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` compiles a workspace component with one `ghc --make`, not per module. The dependency plugin runs as the component's discovery edge (the `plugin` tasks), and nothing reads its JSON.

M0 parses the JSON and emits a compile action per module: the one dynamic output (`DESIGN.md` §8). It splits a workspace component's compile node per module, on the graph constructor (the `graph-constructor` tasks); a dependency keeps its `--make` node (`DESIGN.md` §10). Compiles are one-shot `ghc -c` through response files, the least of the toolchain layer (TASK-21). A module's compile reads the interfaces it imports from other units, and the units' stamps only when it runs splices, which is why it needs TASK-62. It tightens the coarse wiring, in which every compile reads every preprocessed and generated module of its component.

The Ninja export of the per-module plan (static compile edges, one dyndep edge per unit from the plugin's JSON) is the oracle: the engine's build and the Ninja build of one plan must agree.

Order. The split multiplies the places where a consumer names a producer's path. It can be written today, but written before Lattice's own configured unit (TASK-53) and a unit's analysis as a planning task (TASK-59), it is done over on the new shape. That is a preference of order, not a prerequisite.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace component's compile node is one action per module, made from the plugin's JSON
- [ ] #2 A dependency keeps its `--make` node
- [ ] #3 A compile is a one-shot `ghc -c` through a response file
- [ ] #4 The Ninja export of the per-module plan has static compile edges and one dyndep edge per unit
- [ ] #5 The engine's build and the Ninja build of one plan agree
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
