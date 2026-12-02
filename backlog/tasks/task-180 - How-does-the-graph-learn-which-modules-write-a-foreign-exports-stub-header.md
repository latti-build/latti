---
id: TASK-180
title: How does the graph learn which modules write a foreign export's stub header?
status: To Do
assignee: []
created_date: '2026-12-02T04:50:57Z'
updated_date: '2026-12-02T05:46:47Z'
labels:
  - module-graph
  - graph-constructor
dependencies: []
priority: low
type: spike
ordinal: 64200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §8 has two sentences that do not agree. In the Ninja export a stub header from a foreign export is an implicit output of its module's compile edge, "reported by the module graph", which replaces Cabal's rule that every C source is compiled after every Haskell module. In the graph constructor a discovery edge's file may name only declared artifacts and sources, so that a dynamic output adds edges and never nodes. A stub header that the module graph reports is an output no analysis declared: nothing says whether a discovery file may add an output to a declared action, and the action vocabulary lists `<Module>_stub.h` among a compile's outputs without saying how it is known.

`latti` declares no stub header (`Latti.Action`): a C source's compile comes after the component's modules, and reads the header as a file no action produces.

Blocked on the answer: a stub header as a declared output, which a checked discovery file needs for a C source that includes one (TASK-47) and the store needs to bring it back (`DESIGN.md` §9); and a C source compiled after the one module whose header it includes, not after all of them.

Options. The module graph reports it, and a discovery file may add an implicit output to an action that is declared, as Ninja's dyndep allows: the dependency plugin then has to know of a foreign export, which GHC's downsweep, reading a module's header and its imports, does not see. Or a planning query over the source's text, as for the C source `hsc2hs` writes for `#def` (§8): cheap, and wrong for a declaration that CPP or a splice produces. Or every module declares one and its action leaves an empty file where GHC wrote none, close to what §8 has for `c2hs`: an output per module that almost none has, and a C source that includes a header its module no longer writes compiles against the empty file where it should fail. Or the analysis declares the header as an output its action may not write: whose it is, is known when the graph is made, and whether it exists, once the action ran. That needs absence to mean something exact: how a trace and the store record an output that was not written, whether a header written by an earlier run is removed when the foreign export goes, that a C source which includes an absent header fails with the compiler's error, and what `ninja` does with a declared output its edge did not write. It is not dynamic graph construction, and is not to grow into it. The same shape may fit other files a compile may write (the HPC `.mix` files), and what is found may inform the directory outputs of TASK-157, without either spike waiting for the other.

Two-way: the engine's traces carry a version, and an export is written again by `latti plan`.

What settles it: what the plugin can report of a foreign export without typechecking the module, what `ninja` does with an implicit output that a dyndep file adds, and whether a query over the text misses a real case on Hackage. It settles before a C source is ordered after the modules whose headers it includes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 says how the graph learns that a module writes a stub header, and its two sentences agree: the implicit output of the export's compile edge, and what a discovery edge's file may name
- [ ] #2 The notes say what the dependency plugin can report of a foreign export without typechecking, and what `ninja` does with an implicit output a dyndep file adds
- [ ] #3 Tasks are created for what the answer makes possible, and the lines of `DESIGN.md` that name this spike are removed
- [ ] #4 The notes say what an output that its action may not write would mean in a trace, in the store and to `ninja`, whether or not the answer uses one
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
