---
id: TASK-15
title: A workspace component compiles one module per action
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-02T04:50:59Z'
labels:
  - module-graph
  - toolchain
milestone: m-8
dependencies: []
type: feature
ordinal: 64000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti` compiles a workspace component with one `ghc --make` per pair of ways, made exact by the module graph's makefile (`latti/README.md`, "`ghc --make` per component"). An edit to one module starts GHC over the whole component, the engine can neither cache nor schedule a module, and early cutoff stops at the component.

`DESIGN.md` §10 has the build node of a workspace package's component be a module, and §8 the shape: the module list is static, so every module has a compile node before the build starts, and the unit's module graph is a discovery edge whose file adds to each compile the interfaces of the home modules it imports. The dependency plugin already runs as that discovery edge and writes its JSON beside the makefile; nothing reads the JSON. A dependency keeps its `--make` node. A compile is a one-shot `ghc -c`.

What a compile per module brings with it (§10), and what of it is here. A module that runs splices reads the objects of the home modules its splices load (those its imports reach, transitively, since one-shot GHC links them): that is here, since a build without it is wrong. A foreign export's stub header has to be there before a C source that includes it is compiled: that is here too, with the header not a declared output, as today (`Latti.Action`), which `latti/README.md` says; how the graph learns which modules write one is undecided (TASK-180). A `.hs-boot` file is a node of its own: that is TASK-173, and until then a component that has one keeps its `--make` node.

With a compiler the plugin does not run on, the discovery edge is `ghc -M` (§10). Whether the split can be made from it is part of TASK-63; until its answer is built, a component on such a compiler keeps its `--make` node.

The Ninja export of the same plan is the oracle, in three senses kept apart: both run the one graph (graph correctness), each one's build after an edit leaves what its own clean build leaves (incremental correctness), and the engine runs no compile beyond what the edit reaches (minimality). The two need not run the same compiles: once interfaces are digested by their ABI hash (TASK-13) the engine cuts off importers that Ninja's `restat` on modification times does not.

What a module reads of other units stays as the `--make` node has it: the closure node's outputs and the stamp of every unit of the closure (`latti/README.md`, "A workspace component's compile reads its closure whole"). Reading only the interfaces a module imports from other units is TASK-119.

Who benefits: anyone editing a workspace package, whose rebuild then costs the modules the edit reaches; and the store, whose entries become modules.

A unit's analysis as a planning task (TASK-59) changes where these nodes are made; either can be written first, and the second is written on the first one's shape.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace component with no `.hs-boot` file has one compile action per module, each a one-shot `ghc -c` through a response file; a component with one keeps its `--make` node (TASK-173)
- [ ] #2 Minimality: an edit to one module runs no compile but that module's and those of the modules that import it, directly or not
- [ ] #3 A dependency keeps its `--make` node, and so does a workspace component on a compiler the dependency plugin does not run on
- [ ] #4 `latti` builds this repository and the `latti-projects` fixtures this way and their suites pass; a fixture covers a splice that uses a home module which itself imports another, so that the splice's compile reads the objects of both, and a C source that includes a foreign export's stub header, which is there when the C source is compiled
- [ ] #5 The Ninja export of the plan has a static compile edge per module and one dyndep edge per unit, and `ninja` builds it
- [ ] #6 Graph correctness: the engine and `ninja` each build a fixture's plan from clean, and their outputs are byte-identical where GHC's outputs are deterministic; the notes name any output that is not
- [ ] #7 Incremental correctness: after a sequence of edits to a fixture (a module's body, an export's type, a module a splice uses), the engine's build and `ninja`'s each leave the outputs their own clean build of the edited sources leaves
- [ ] #8 `latti/README.md` says which workspace components keep a `--make` node, and that a stub header is not a declared output
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
